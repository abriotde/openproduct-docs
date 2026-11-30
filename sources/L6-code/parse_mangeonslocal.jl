#!/usr/local/bin/julia
using ArgParse

######### https://www.mangeons-local.bzh ##############
# WordPress site + "Directorist" directory plugin.
#  - sitemap_index.xml lists at_biz_dir-sitemapN.xml : the producers directory,
#    one page per producer : https://www.mangeons-local.bzh/producteurs/<slug>/
#    (post-sitemapN.xml are blog articles : no address / contact, not imported)
#  - each page embeds a schema.org LocalBusiness (JSON-LD) : name, GPS position,
#    address, e-mail, website, and info blocks (phone, "Vous êtes…", labels, hours)
#  - the public WordPress REST API gives the description and the categories
#    (not available in the page) : 6 requests for the whole directory.
#
# Categories : the 24 product categories of the site are converted to "A"+X.
# A producer in several categories gets the most frequent letter (first one if tie).
# Label "Certification bio" => tag AB.

import DBInterface, HTTP, JSON, Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

function parse_commandline()
	s = ArgParseSettings()
	@add_arg_table s begin
	 "--limit"
		 help = "Import at most this number of producers (0 = no limit)."
		 arg_type = Int
		 default = 0
	 "--dry-run"
		 help = "Parse and print the producers, do not write in the database."
		 action = :store_true
	 "--delay"
		 help = "Seconds to wait between requests."
		 arg_type = Float64
		 default = 0.3
	end
	return parse_args(s)
end

const MANGEONS_URL = "https://www.mangeons-local.bzh"
const MANGEONS_TAG_AB = 2 # Tag bit "AB" (Agriculture Biologique), see OpenProduct.jl/src/tag.jl

# Site category (slug) => letter after "A" (Alimentaire)
const MANGEONS_CATEGORIES = Dict(
	"producteurs-locaux-legumes-bretagne" => "M",                       # Maraichers
	"producteurs-locaux-fruits-bretagne" => "F",                        # Fruit
	"producteur-miel-bretagne" => "N",                                  # Apiculteurs
	"eleveurs-locaux-boeuf-bretagne" => "2",                            # Eleveurs
	"eleveurs-locaux-porc-bretagne" => "2",
	"eleveurs-locaux-agneau-chevre-mouton-bretagne" => "2",
	"eleveurs-locaux-volaille-bretagne" => "2",
	"producteurs-locaux-oeufs-bretagne" => "2",
	"bieres-bretonnes" => "F",                                          # Boissons
	"cidreries-bretagne" => "F",
	"vin-bretagne" => "F",
	"distillerie-bretonne" => "F",
	"producteur-jus-boissons-bretagne" => "F",
	"producteurs-fromages-bretagne" => "L",                             # Fromagers (ou lait)
	"producteur-locaux-lait-glace-beurre-bretagne" => "L",
	"moulins-farine-bretagne" => "C",                                   # Céréaliers
	"pecheur-ostreiculteurs-locaux-bretagne" => "P",                    # Poisson / Fruits de mer
	# Autres : aromates, thé, algues, champignons, escargots, glaces, insectes
)

#### Helpers

function mangeons_get(url::AbstractString)::Union{String, Nothing}
	response = HTTP.get(url; status_exception=false, request_timeout=30, retries=3)
	response.status == 200 ? String(response.body) : nothing
end

# Text of an HTML fragment (entities decoded, spaces normalized).
function mangeons_text(html)::Union{String, Missing}
	(html isa AbstractString && strip(html) != "") || return missing
	# Gumbo.text neither separates blocks ("</p><p>" would give "word.Word") nor
	# keeps blank text nodes, so mark the block ends with a visible separator.
	html = replace(html, r"(</(?:p|h[1-6]|li|div|ul|ol|blockquote)>|<br\s*/?>)"i => m -> m*"\uE000")
	text = replace(Gumbo.text(Gumbo.parsehtml(html).root), '\uE000' => ' ')
	text = strip(replace(text, r"\s+" => " "))
	text == "" ? missing : String(text)
end

function mangeons_website(url)::Union{String, Missing}
	url = mangeons_text(url)
	(ismissing(url) || occursin(r"\s", url)) && return missing
	occursin(r"^https?://"i, url) ? url : "https://"*url
end

# French phone numbers (10 digits), +33 / 0033 prefixes converted to 0.
function mangeons_phones(s)::Vector{String}
	phones = String[]
	ismissing(s) && return phones
	for m in eachmatch(r"(?:\+|00)?\d[\d\s.\-()]{7,}\d", s)
		digits = replace(m.match, r"\D" => "")
		startswith(digits, "0033") && (digits = "0"*digits[5:end])
		startswith(digits, "330") && length(digits) == 12 && (digits = digits[3:end]) # "+330674252109"
		startswith(digits, "33") && length(digits) == 11 && (digits = "0"*digits[3:end])
		length(digits) == 10 && push!(phones, digits)
	end
	unique(phones)
end

# Content of <meta property="..." content="...">
function mangeons_meta(html::String, property::String)::Union{String, Missing}
	r = findfirst("<meta property=\""*property*"\" content=\"", html)
	isnothing(r) && return missing
	start = last(r) + 1
	stop = findnext('"', html, start)
	isnothing(stop) ? missing : String(html[start:stop-1])
end

# schema.org LocalBusiness of the page (JSON-LD).
function mangeons_local_business(html::String)::Union{Dict, Nothing}
	open = "<script type=\"application/ld+json\">"
	pos = 1
	while (r = findnext(open, html, pos)) !== nothing
		start = last(r) + 1
		stop = findnext("</script>", html, start)
		isnothing(stop) && break
		try
			json = JSON.parse(html[start:first(stop)-1])
			if json isa Dict && get(json, "@type", "") == "LocalBusiness"
				return json
			end
		catch err
			# not valid JSON : next block
		end
		pos = last(stop) + 1
	end
	nothing
end

# Label => value of the info blocks of the page (phone, e-mail, website, ...).
function mangeons_info(doc)::Dict{String, String}
	info = Dict{String, String}()
	for block in eachmatch(sel"div.directorist-single-info", doc.root)
		labels = eachmatch(sel"span.directorist-single-info__label__text", block)
		values = eachmatch(sel"div.directorist-single-info__value", block)
		(isempty(labels) || isempty(values)) && continue
		label = strip(Gumbo.text(labels[1]))
		value = strip(replace(Gumbo.text(values[1]), r"\s+" => " "))
		value == "" || (info[label] = value)
	end
	info
end

# Value of the info block whose label starts with `prefix` (labels end with "…" or ":" sometimes).
function mangeons_field(info::Dict{String, String}, prefix::String)::Union{String, Missing}
	for (label, value) in info
		startswith(label, prefix) && return value
	end
	missing
end

# "<address>, <zip> <city>" typed by the producer => (address, zip, city),
# or nothing (ex: long OpenStreetMap address without the city after the zip).
function mangeons_split_address(addr::AbstractString)
	m = match(r"^(.*?)[,\s]+([0-9]{5})\s+([^,0-9][^,]*?)\s*(?:,\s*France)?$", addr)
	isnothing(m) && return nothing
	(String(strip(m.captures[1], [',', ' '])), parse(Int32, m.captures[2]), String(strip(m.captures[3])))
end

function mangeons_float(x)::Union{Float64, Nothing}
	x isa Real && return Float64(x)
	x isa AbstractString ? tryparse(Float64, x) : nothing
end

#### Sitemap and REST API

# URLs of the producers, from the sitemaps at_biz_dir-sitemapN.xml.
function mangeons_sitemap()::Vector{String}
	index = mangeons_get(MANGEONS_URL*"/sitemap_index.xml")
	isnothing(index) && error("Can not read "*MANGEONS_URL*"/sitemap_index.xml")
	urls = String[]
	for m in eachmatch(r"<loc>\s*([^<\s]*/at_biz_dir-sitemap[0-9]*\.xml)\s*</loc>", index)
		xml = mangeons_get(m.captures[1])
		isnothing(xml) && (println("WARNING : can not read ", m.captures[1]); continue)
		for u in eachmatch(r"<loc>\s*([^<\s]*/producteurs/[^<\s/]+/?)\s*</loc>", xml)
			push!(urls, endswith(u.captures[1], "/") ? u.captures[1] : u.captures[1]*"/")
		end
	end
	unique(urls)
end

# link => Dict(:content, :categories (slugs), :date, :modified) for all producers
# (description and categories are not in the page).
function mangeons_rest()::Dict{String, Dict{Symbol, Any}}
	rest = Dict{String, Dict{Symbol, Any}}()
	base = MANGEONS_URL*"/wp-json/wp/v2/"
	cats = Dict{Int, String}()
	body = mangeons_get(base*"at_biz_dir-category?per_page=100&_fields=id,slug")
	isnothing(body) || for c in JSON.parse(body)
		cats[c["id"]] = c["slug"]
	end
	page = 1
	while true
		body = mangeons_get(base*"at_biz_dir?per_page=100&page="*string(page)*"&_fields=link,date,modified,content,at_biz_dir-category")
		isnothing(body) && break # a page after the last one is an error
		items = JSON.parse(body)
		isempty(items) && break
		for it in items
			link = endswith(it["link"], "/") ? it["link"] : it["link"]*"/"
			rest[link] = Dict{Symbol, Any}(
				:content => get(get(it, "content", Dict()), "rendered", ""),
				:categories => [get(cats, id, "") for id in get(it, "at_biz_dir-category", [])],
				:date => get(it, "date", nothing),
				:modified => get(it, "modified", nothing),
			)
		end
		page += 1
	end
	rest
end

#### Producers

# Most frequent letter of the categories (first one if tie), "X" if none/unknown.
function mangeons_category(slugs)::String
	letters = [get(MANGEONS_CATEGORIES, s, "X") for s in slugs]
	isempty(letters) && return "AX"
	counts = Dict{String, Int}()
	for l in letters
		counts[l] = get(counts, l, 0) + 1
	end
	best = maximum(values(counts))
	"A"*first(filter(l -> counts[l] == best, letters))
end

# Returns the OpenProductProducer of a page, or missing if it can not be located.
function parse_mangeonslocal_producer(url::String, rest::Dict{Symbol, Any})::Union{OpenProductProducer, Missing}
	html = mangeons_get(url)
	isnothing(html) && return missing
	ld = mangeons_local_business(html)
	isnothing(ld) && return missing
	info = mangeons_info(Gumbo.parsehtml(html))
	field(prefix) = mangeons_field(info, prefix)

	name = mangeons_text(get(ld, "name", nothing))
	ismissing(name) && return missing

	# Contacts
	email = mangeons_text(get(ld, "email", nothing))
	(!ismissing(email) && occursin(r"^[^@\s]+@[^@\s]+$", email)) || (email = missing)
	phones = mangeons_phones(field("Téléphone"))
	if isempty(phones)
		for cp in get(ld, "contactPoint", [])
			append!(phones, mangeons_phones(get(cp, "telephone", missing)))
		end
	end
	phoneNumber = length(phones) >= 1 ? phones[1] : missing
	phoneNumber2 = length(phones) >= 2 ? phones[2] : missing
	site = mangeons_website(get(ld, "url", nothing))
	ismissing(site) && (site = mangeons_website(field("Site internet")))
	websites = Union{Missing, String}[]
	ismissing(site) || push!(websites, site)
	push!(websites, url) # the page of the producer on mangeons-local (always available)

	# Position : given by the site
	geo = get(ld, "geo", Dict())
	lat = mangeons_float(get(geo, "latitude", nothing))
	lon = mangeons_float(get(geo, "longitude", nothing))
	addressText = mangeons_text(get(get(ld, "address", Dict()), "streetAddress", nothing))
	ismissing(addressText) && (addressText = mangeons_text(field("Adresse principale")))
	address = city = missing
	postCode = missing
	split = ismissing(addressText) ? nothing : mangeons_split_address(addressText)
	if !isnothing(split)
		address, postCode, city = split
	end
	if isnothing(lat) || isnothing(lon) || lat == 0 || lon == 0
		# No position : locate it from the address
		ismissing(addressText) && return missing
		lat, lon, _, postCode_, city_, address_ = OpenProduct.getXYFromAddress2(addressText)
		lat == 0 && return missing
		ismissing(city) && (city = city_; postCode = postCode_; address = address_)
	elseif isnothing(split)
		# Long address without "<zip> <city>" : city and zip from the position.
		_, _, _, postCode_, city_, address_ = OpenProduct.getAddressFromXY(lat, lon)
		city_ == "" && return missing
		city = city_
		postCode = postCode_
		address = address_
	end
	postCode = postCode isa AbstractString ? parse(Int32, postCode) : Int32(postCode)
	address = ismissing(address) ? "" : string(address)
	city = string(city)

	# Texts
	cats = get(rest, :categories, String[])
	description = mangeons_text(get(rest, :content, nothing))
	ismissing(description) && (description = mangeons_text(get(ld, "description", nothing)))
	texts = String[]
	ismissing(description) || push!(texts, description)
	kind = field("Vous êtes") # Producteur / Producteur-transformateur
	labels = field("Labels et pratiques")
	ismissing(labels) || push!(texts, "Labels et pratiques : "*labels)
	hours = field("Horaires et modalités")
	openingHours = missing
	if !ismissing(hours)
		if occursin(r"lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche"i, hours)
			openingHours = hours
		else
			push!(texts, "Modalités : "*hours)
		end
	end
	text = isempty(texts) ? name : join(texts, "\n\n")
	shortDescription = ismissing(kind) ? "Producteur" : kind
	tag = (!ismissing(labels) && occursin(r"certification bio|agriculture biologique"i, labels)) ? MANGEONS_TAG_AB : 0

	date = get(rest, :date, nothing)
	modified = get(rest, :modified, nothing)
	startdate = date isa AbstractString && length(date) >= 10 ? date[1:10] : missing
	lastUpdateDate = modified isa AbstractString && length(modified) >= 19 ? DateTime(modified[1:19]) : now()

	OpenProductProducer(
		lat, lon, 1.0, name, missing, missing, city, postCode,
		address, phoneNumber, phoneNumber2, missing, email, websites,
		shortDescription, text, MANGEONS_URL, mangeons_meta(html, "og:image"), openingHours, mangeons_category(cats),
		startdate, missing, lastUpdateDate, tag
	)
end

#### Crawl

# Parse and insert one page, never throws (one bad page must not stop the crawl).
function mangeons_import(url::String, rest::Dict{Symbol, Any}, delay::Float64, dryRun::Bool)::Bool
	producer = missing
	try
		producer = parse_mangeonslocal_producer(url, rest)
		if ismissing(producer)
			println("SKIP (can not read / locate) : ", url)
		elseif dryRun
			println(producer)
		else
			id = insertOnDuplicateUpdate(importer_db(Dict("dry-run" => dryRun)), producer)
			id <= 0 && println("Fail insert producer : ", producer)
		end
	catch err
		println("ERROR mangeons-local ", url, " : ", err)
	end
	sleep(delay)
	!ismissing(producer)
end

function crawl_mangeonslocal(args)
	urls = mangeons_sitemap()
	rest = mangeons_rest()
	println("Sitemap : ", length(urls), " producers; REST API : ", length(rest), " producers.")
	list = args["limit"] > 0 ? urls[1:min(end, args["limit"])] : urls
	nb = 0
	for (i, url) in enumerate(list)
		println("[", i, "/", length(list), "] ", url)
		mangeons_import(url, get(rest, url, Dict{Symbol, Any}()), args["delay"], args["dry-run"]) && (nb += 1)
	end
	println(nb, "/", length(list), " producers imported.")
end

args = parse_commandline()
crawl_mangeonslocal(args)

# parse_mangeonslocal_producer("https://www.mangeons-local.bzh/producteurs/little-joy-kombucha/", Dict{Symbol, Any}())

isnothing(_IMPORTER_DB[]) || DBInterface.close!(_IMPORTER_DB[])

exit()
