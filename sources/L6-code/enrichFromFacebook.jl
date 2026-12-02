#!/usr/bin/env julia
#=
	Complete producers having a Facebook page (website_1 or website_2) with the official Graph API.
	ONLY EMPTY fields in DB are filled (nothing is ever overwritten).

	REQUIRED : Meta must have granted your app the "Page Public Metadata Access" feature
	(or "Page Public Content Access"), else the API answers error 100 for pages you don't manage.

	Credentials : NEVER write them in this file. Use environment variables :
		export FACEBOOK_CLIENT_ID=...  FACEBOOK_CLIENT_SECRET=...      # app token (does not expire)
		# or
		export FACEBOOK_CLIENT_TOKEN=...                           # a user / page token

	Default = dry run (nothing written). Add --apply to update the DB.

	Usage:
		julia enrichFromFacebook.jl [--apply] [--limit 50] [--id 123] [--check]
=#
using ArgParse
import HTTP, JSON, URIs, DBInterface, LibPQ, TOML

include("connect.jl")

const GRAPH_VERSION = "v21.0"
const GRAPH_URL = "https://graph.facebook.com/"*GRAPH_VERSION*"/"
const FIELDS = "id,name,about,phone,emails,website,single_line_address,location{street,city,zip,latitude,longitude}"
# First path segments that are not a page
const NOT_PAGE = Set(["groups", "events", "share", "watch", "photo", "photos", "reel", "reels", "story.php",
	"permalink.php", "hashtag", "marketplace", "login", "sharer", "sharer.php", "plugins", "tr", "dialog"])

function parse_commandline()
	s = ArgParseSettings()
	@add_arg_table! s begin
		"--apply"; help = "Write in DB (default: dry run)"; action = :store_true
		"--limit"; help = "Max number of producers"; arg_type = Int; default = 50
		"--id"; help = "Only this producer id"; arg_type = Int; default = 0
		"--check"; help = "Only test the credentials and the API access, then exit"; action = :store_true
		"--out"; help = "CSV report"; default = "enrichFromFacebook.csv"
	end
	parse_args(s)
end

function get_env_value(key)
	env = Base.ENV
	value = missing
	if haskey(env, key)
		value = env[key]
	end
	if ismissing(value) || value==""
		global OP_ENV_FILE
		conf = TOML.parsefile(OP_ENV_FILE)
		if haskey(conf, key)
			value = conf[key]
		end
	end
	value
end

function getToken()
	# NB : connect.jl defines OP_ENV ("dev"/"prod"), Base.ENV holds the environment variables
	env = Base.ENV
	token = get_env_value("FACEBOOK_CLIENT_TOKEN")
	if !ismissing(token)
		println("Use FACEBOOK_CLIENT_TOKEN", token)
		return token
	else
		id = get_env_value("FACEBOOK_CLIENT_ID")
		secret = get_env_value("FACEBOOK_CLIENT_SECRET")
		if !ismissing(id) && !ismissing(secret)
			println("Use FACEBOOK_CLIENT_ID & FACEBOOK_CLIENT_SECRET")
			return id*"|"*secret
		end
	end
	println("ERROR : set FACEBOOK_CLIENT_ID and FACEBOOK_CLIENT_SECRET in the environment.", env)
	exit(1)
end

#=
	Facebook URL => Graph page identifier (username or numeric id), or nothing
	https://www.facebook.com/SireKorrigan                  => "SireKorrigan"
	https://www.facebook.com/p/La-Belle-De-La-Baie-6155..  => "6155..."
	https://www.facebook.com/profile.php?id=1000666...     => "1000666..."
	https://www.facebook.com/pages/Name/123456             => "123456"
=#
function facebookPageId(url::AbstractString)
	u = try URIs.URI(strip(startswith(url, "http") ? url : "https://"*url)) catch; return nothing end
	!occursin(r"(^|\.)facebook\.com$"i, u.host) && !occursin(r"(^|\.)fb\.com$"i, u.host) && return nothing
	if u.path == "/profile.php" || u.path == "/profile.php/"
		q = URIs.queryparams(u)
		return get(q, "id", nothing)
	end
	segs = filter(!isempty, split(u.path, '/'))
	isempty(segs) && return nothing
	first_seg = lowercase(segs[1])
	first_seg in NOT_PAGE && return nothing
	if first_seg == "p" && length(segs) >= 2
		m = match(r"(\d{6,})/?$", segs[2])
		return isnothing(m) ? nothing : m.captures[1]
	elseif first_seg == "pages" && length(segs) >= 3
		return segs[end]
	end
	# "Some-Page-Name-109243464079391" => numeric id
	m = match(r"-(\d{8,})$", segs[1])
	!isnothing(m) && return m.captures[1]
	URIs.unescapeuri(segs[1])
end

# Phone => 10 digits french number, or nothing
function normPhone(p)
	d = filter(isdigit, p)
	if startswith(d, "0033"); d = "0"*d[5:end]
	elseif startswith(d, "33") && length(d) == 11; d = "0"*d[3:end]
	end
	(length(d) == 10 && d[1] == '0' && d[2] != '0') ? d : nothing
end

const SMALL_WORDS = Set(["de", "du", "des", "la", "le", "les", "sur", "sous", "en", "et", "au", "aux", "l", "d"])
prettify(s) = join([(i > 1 && w in SMALL_WORDS) ? w : titlecase(w) for (i, w) in enumerate(split(lowercase(strip(s)), r"\s+"))], " ")

#=
	@return (:ok, Dict) | (:notfound, nothing) | (:fatal, message) | (:retry, message) | (:error, message)
=#
function getPage(token, pageId)
	r = try
		url = GRAPH_URL*URIs.escapeuri(pageId)*"?fields="*URIs.escapeuri(FIELDS)
		println("URL:", url, ", Token:", token)
		HTTP.get(url,
			["Authorization" => "Bearer "*token],
			request_timeout=30, connect_timeout=15,
			status_exception=false)
	catch err
		return :error, string(err)
	end
	body = JSON.parse(String(r.body))
	if r.status == 200
		return :ok, body
	end
	err = get(body, "error", Dict())
	code = get(err, "code", 0)
	msg = get(err, "message", "HTTP "*string(r.status))
	if code in (190, 102, 10, 200) || occursin(r"pages_read_engagement|Page Public (Content|Metadata) Access"i, msg)
		return :fatal, "[$code] $msg"          # token / permission problem : no need to continue
	elseif code in (4, 17, 32, 613, 80001)
		return :retry, "[$code] $msg"          # rate limit
	elseif code == 100 || code == 803 || r.status == 404
		return :notfound, "[$code] $msg"
	end
	:error, "[$code] $msg"
end

function main()
	args = parse_commandline()
	apply = args["apply"]
	token = getToken()

	if args["check"]
		status, res = getPage(token, "facebook")   # public page of Facebook itself
		println("Check => ", status, " : ", status == :ok ? get(res, "name", "") : res)
		exit(status == :ok ? 0 : 1)
	end

	println(apply ? "MODE: APPLY (DB will be updated)" : "MODE: DRY RUN (use --apply to update DB)")
	db = OpenProduct.get_connection(ROOT_PATH)

	where_id = args["id"] > 0 ? "AND id = $(args["id"])" : ""
	sql = """SELECT id, company_name, post_code, website_1, website_2,
				coalesce(phone_number_1,'') AS phone, coalesce(email,'') AS email,
				coalesce(address,'') AS address, coalesce(city,'') AS city,
				coalesce(short_description,'') AS short_description,
				latitude, longitude
			FROM producers
			WHERE (website_1 ILIKE '%facebook.com%' OR website_2 ILIKE '%facebook.com%')
				AND status NOT IN ('hs','hors-sujet')
				AND (coalesce(phone_number_1,'')='' OR coalesce(email,'')='' OR coalesce(address,'')=''
					OR coalesce(short_description,'')='' OR coalesce(website_2,'')='' )
				$where_id
			ORDER BY id LIMIT \$1"""
	rows = collect(DBInterface.execute(db, sql, [args["limit"]]))
	println(length(rows), " producers to process")

	report = open(args["out"], "w")
	println(report, "id;name;field;value;page")
	nbUpd = 0
	failsInARow = 0
	counts = Dict{Symbol,Int}()
	for row in rows
		fbUrl = ""
		for site in (row.website_1, row.website_2)
			!ismissing(site) && occursin(r"facebook\.com"i, site) && (fbUrl = site; break)
		end
		pageId = facebookPageId(fbUrl)
		if isnothing(pageId)
			counts[:skipped] = get(counts, :skipped, 0) + 1
			continue
		end
		status, page = getPage(token, pageId)
		if status == :retry
			println("Rate limit reached : ", page, " => stop. Retry later."); break
		end
		counts[status] = get(counts, status, 0) + 1
		if status == :fatal
			println("STOP : ", page)
			println("  => The app needs Meta approval for \"Page Public Metadata Access\" (or pages_read_engagement on pages you manage).")
			println("  => Check credentials with: julia enrichFromFacebook.jl --check")
			break
		elseif status != :ok
			println("#", row.id, " ", row.company_name, " (", pageId, ") => ", status, " ", first(string(page), 120))
			# Error 100 is also returned when the app lacks access : stop after 3 failures in a row
			failsInARow += 1
			if failsInARow >= 3
				println("STOP : 3 failures in a row. Probably missing access : the app needs Meta approval for")
				println("  \"Page Public Metadata Access\". Check credentials with: julia enrichFromFacebook.jl --check")
				break
			end
			continue
		end
		failsInARow = 0

		name = replace(row.company_name, ";" => ",")
		sets = String[]; vals = Any[]
		function addField(field, val, guard)
			println("    ", field, " = ", val)
			println(report, row.id, ";", name, ";", field, ";", replace(string(val), ";" => ","), ";", fbUrl)
			push!(vals, val)
			push!(sets, field*" = CASE WHEN "*guard*" THEN \$"*string(length(vals))*" ELSE "*field*" END")
		end
		println("#", row.id, " ", row.company_name, " (", pageId, ")")

		# phone
		if row.phone == "" && haskey(page, "phone")
			p = normPhone(page["phone"])
			!isnothing(p) && addField("phone_number_1", p, "coalesce(phone_number_1,'')=''")
		end
		# email
		if row.email == "" && !isempty(get(page, "emails", []))
			e = lowercase(strip(page["emails"][1]))
			occursin(r"^[^@\s]+@[^@\s]+\.[a-z]{2,}$", e) && addField("email", e, "coalesce(email,'')=''")
		end
		# short description ("about")
		if row.short_description == "" && !isempty(strip(get(page, "about", "")))
			addField("short_description", strip(page["about"])[1:min(end, 250)], "coalesce(short_description,'')=''")
		end
		# website => website_2 (only when empty and not a social network)
		site = strip(get(page, "website", ""))
		if site != "" && (ismissing(row.website_2) || row.website_2 == "") && !occursin(r"facebook\.com|instagram\.com"i, site)
			addField("website_2", site, "coalesce(website_2,'')=''")
		end
		# address (only when empty AND postcode matches DB, or DB postcode invalid)
		loc = get(page, "location", Dict())
		zip = get(loc, "zip", "")
		street = strip(get(loc, "street", ""))
		if row.address == "" && street != "" && occursin(r"^\d{5}$", zip) && (row.post_code < 1000 || string(row.post_code) == zip)
			city = strip(get(loc, "city", ""))
			addField("address", street*", "*zip*" "*city, "coalesce(address,'')=''")
			if row.post_code < 1000
				addField("post_code", parse(Int, zip), "(coalesce(post_code,0)<1000 OR post_code>100000)")
			end
			if row.city == "" && city != ""
				addField("city", city, "coalesce(city,'')=''")
			end
		end
		if (ismissing(row.latitude) || row.latitude == 0) && haskey(loc, "latitude") && haskey(loc, "longitude") &&
				(row.address != "" || row.post_code >= 1000)
			addField("latitude", Float64(loc["latitude"]), "coalesce(latitude,0)=0")
			addField("longitude", Float64(loc["longitude"]), "coalesce(longitude,0)=0")
		end

		if apply && !isempty(sets)
			push!(vals, row.id)
			DBInterface.execute(db, "UPDATE producers SET "*join(sets, ", ")*" WHERE id = \$"*string(length(vals)), vals)
			nbUpd += 1
		end
		sleep(0.3)
	end
	close(report)
	println("Results : ", counts)
	println(apply ? "$nbUpd producers updated." : "Dry run: nothing written.", " Report: ", args["out"])
	DBInterface.close!(db)
end

main()
