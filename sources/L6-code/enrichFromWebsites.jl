#!/usr/local/bin/julia
#=
	Visit website_1 / website_2 of producers and look for phone number, email and address.
	ONLY EMPTY fields in DB are filled (nothing is ever overwritten).

	Default = dry run (nothing written). Add --apply to update the DB.

	Usage:
		julia enrichFromWebsites.jl [--apply] [--limit 50] [--id 123] [--status ok]
=#
using ArgParse
import HTTP, DBInterface, LibPQ

include("connect.jl")

function parse_commandline()
	s = ArgParseSettings()
	@add_arg_table! s begin
		"--apply"; help = "Write in DB (default: dry run)"; action = :store_true
		"--limit"; help = "Max number of producers"; arg_type = Int; default = 50000
		"--id"; help = "Only this producer id"; arg_type = Int; default = 0
		"--status"; help = "website_status to process"; default = "ok"
		"--out"; help = "CSV report"; default = "enrichFromWebsites.csv"
	end
	parse_args(s)
end

const SOCIAL = r"(facebook|instagram|twitter|linkedin|youtube|tiktok|pinterest|google)\."i
const JUNK_EMAIL = r"(\.(png|jpe?g|gif|webp|svg|css|js)$|sentry|wixpress|example\.|domain\.|votreadresse|@2x|exemple)"i
const RE_EMAIL = r"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}"
const RE_TEL_HREF = r"href=[\"']tel:([^\"']+)[\"']"i
const RE_MAILTO = r"mailto:([^\"'?\s>]+)"i
const RE_PHONE = r"(?<![\d])(?:(?:\+|00)33[\s.\-]?\(?0?\)?|0)[1-9](?:[\s.\-]?\d{2}){4}(?![\d])"
const RE_ADDR = r"(\d{1,4}\s?(?:bis|ter)?[,\s]+(?:rue|route|chemin|impasse|avenue|av\.|place|lieu[\s\-]dit|lieudit|allée|allee|boulevard|bd|zone|za|zi|hameau|quai|cours|passage|ruelle|le|la)\b[^<>\n\"]{3,80}?)[,\s\-]+(\d{5})\s+([A-ZÀ-Ý][A-Za-zÀ-ÿ'’\-]+(?:[\s\-][A-Za-zÀ-ÿ'’\-]+){0,3})"i

function fetchPage(url)::String
	try
		r = HTTP.get(url, request_timeout=20, connect_timeout=15, status_exception=false,
			headers=["User-Agent" => "Mozilla/5.0 (compatible; OpenProductBot/1.0)"],
			redirect=true)
		if r.status == 200
			return String(r.body)
		end
	catch
	end
	""
end

function unescape(s)
	s = replace(s, "&#64;" => "@", "&#x40;" => "@", "&commat;" => "@", "&amp;" => "&", "&nbsp;" => " ", "%20" => "")
	s = replace(s, "[at]" => "@", "(at)" => "@")
	s
end

# Contact-like pages linked from the home page (same domain, max 2)
function contactLinks(base, html)
	links = String[]
	host = HTTP.URI(base).host
	for m in eachmatch(r"href=[\"']([^\"'#]*(?:contact|mentions|propos|nous-trouver|infos)[^\"'#]*)[\"']"i, html)
		u = m.captures[1]
		try
			full = startswith(u, "http") ? u : startswith(u, "//") ? "https:"*u :
				startswith(u, "/") ? string(HTTP.URI(base).scheme, "://", host, u) : rstrip(base, '/')*"/"*u
			if HTTP.URI(full).host == host && !(full in links) && rstrip(full,'/') != rstrip(base,'/')
				push!(links, full)
			end
		catch
		end
		length(links) >= 2 && break
	end
	links
end

normPhone(p) = begin
	d = filter(isdigit, p)
	if startswith(d, "0033"); d = "0"*d[5:end]
	elseif startswith(d, "33") && length(d) == 11; d = "0"*d[3:end]
	end
	(length(d) == 10 && d[1] == '0' && d[2] != '0') ? d : nothing
end

function extract(url)
	html = fetchPage(url)
	html == "" && return nothing
	pages = [html]
	for l in contactLinks(url, html)
		push!(pages, fetchPage(l))
	end
	domain = replace(HTTP.URI(url).host, r"^www\." => "")
	emails, phones, addrs = String[], String[], Tuple{String,String,String}[]
	for (i, page) in enumerate(pages)
		page = unescape(page)
		for m in eachmatch(RE_MAILTO, page)
			e = lowercase(strip(m.captures[1]))
			occursin(RE_EMAIL, e) && !occursin(JUNK_EMAIL, e) && push!(emails, e)
		end
		for m in eachmatch(RE_TEL_HREF, page)
			p = normPhone(m.captures[1]); !isnothing(p) && push!(phones, p)
		end
		text = replace(page, r"<script.*?</script>"is => " ", r"<style.*?</style>"is => " ")
		text = replace(text, r"<[^>]+>" => " ")
		for m in eachmatch(RE_EMAIL, text)
			e = lowercase(m.match)
			!occursin(JUNK_EMAIL, e) && push!(emails, e)
		end
		for m in eachmatch(RE_PHONE, text)
			p = normPhone(m.match); !isnothing(p) && push!(phones, p)
		end
		# JSON-LD PostalAddress first, then plain text pattern
		street = match(r"\"streetAddress\"\s*:\s*\"([^\"]+)\""i, page)
		pc = match(r"\"postalCode\"\s*:\s*\"?(\d{5})\"?"i, page)
		city = match(r"\"addressLocality\"\s*:\s*\"([^\"]+)\""i, page)
		if !isnothing(street) && !isnothing(pc) && !isnothing(city)
			push!(addrs, (strip(street.captures[1]), pc.captures[1], strip(city.captures[1])))
		end
		for m in eachmatch(RE_ADDR, text)
			push!(addrs, (strip(m.captures[1], [' ', ',']), m.captures[2], strip(m.captures[3])))
		end
	end
	# Prefer emails on the site's own domain, then the most frequent one
	freq(v) = isempty(v) ? "" : first(sort(unique(v), by = x -> -count(==(x), v)))
	own = filter(e -> endswith(e, domain), emails)
	email = freq(isempty(own) ? emails : own)
	phone = freq(phones)
	addr = isempty(addrs) ? nothing : first(addrs)
	(email = email, phone = phone, addr = addr)
end

function main()
	args = parse_commandline()
	apply = args["apply"]
	println(apply ? "MODE: APPLY (DB will be updated)" : "MODE: DRY RUN (use --apply to update DB)")
	db = OpenProduct.get_connection(ROOT_PATH)

	where_id = args["id"] > 0 ? "AND id = $(args["id"])" : ""
	sql = """SELECT id, company_name, post_code, website_1, website_2,
				coalesce(phone_number_1, phone_number_2, '') AS phone, coalesce(email,'') AS email,
				coalesce(address,'') AS address, coalesce(city,'') AS city
			FROM producers
			WHERE website_status = \$1 $where_id
				AND status NOT IN ('hs','hors-sujet')
				AND (coalesce(website_1,'')<>'' OR coalesce(website_2,'')<>'')
				AND (coalesce(phone_number_1, phone_number_2, '')='' OR coalesce(email,'')='' OR coalesce(address,'')='')
			ORDER BY id LIMIT \$2"""
	rows = collect(DBInterface.execute(db, sql, [args["status"], args["limit"]]))
	println(length(rows), " producers to process")

	report = open(args["out"], "w")
	println(report, "id;name;field;value;source")
	nbUpd = 0
	for row in rows
		id = row.id
		found = Dict{String,Any}()
		for site in (row.website_1, row.website_2)
			(ismissing(site) || strip(site) == "" || occursin(SOCIAL, site)) && continue
			url = startswith(site, "http") ? strip(site) : "https://"*strip(site)
			res = try extract(url) catch e; println("  ERR ", url, " : ", e); nothing end
			isnothing(res) && continue
			if row.phone == "" && res.phone != "" && !haskey(found, "phone_number_1")
				found["phone_number_1"] = (res.phone, url)
			end
			if row.email == "" && res.email != "" && !haskey(found, "email")
				found["email"] = (res.email, url)
			end
			# Address: only if empty AND post code matches DB (avoid wrong address)
			if row.address == "" && !isnothing(res.addr) && !haskey(found, "address")
				street, pc, city = res.addr
				if row.post_code == 0 || string(row.post_code) == pc
					found["address"] = ("$street, $pc $city", url)
					if row.post_code == 0
						found["post_code"] = (parse(Int, pc), url)
						row.city == "" && (found["city"] = (city, url))
					end
				end
			end
		end
		isempty(found) && continue
		println("#", id, " ", row.company_name)
		sets = String[]; vals = Any[]
		for (field, (val, src)) in found
			println("    ", field, " = ", val, "   <= ", src)
			println(report, id, ";", replace(row.company_name, ";" => ","), ";", field, ";", replace(string(val), ";" => ","), ";", src)
			push!(sets, field*" = \$"*string(length(sets)+1))
			push!(vals, val)
		end
		if apply
			# Guard on emptiness again so nothing existing is overwritten
			guards = join(["coalesce("*f*"::text,'') IN ('','0')" for f in keys(found)], " AND ")
			push!(vals, id)
			DBInterface.execute(db, "UPDATE producers SET "*join(sets, ", ")*
				" WHERE id = \$"*string(length(vals))*" AND "*guards, vals)
			nbUpd += 1
		end
	end
	close(report)
	println(apply ? "$nbUpd producers updated." : "Dry run: nothing written.", " Report: ", args["out"])
	DBInterface.close!(db)
end

main()
