#!/usr/bin/env julia
using ArgParse

######### https://app.cagette.net ##############
# Everything is read from https://app.cagette.net/sitemap.xml :
#  - /group/<id>  : local markets          => categories "AG"
#  - /<slug>      : producers (vendors)    => categories "A"+X from the profession
#  - /app, /map and /<x>/<y> (per region/country pages) are ignored.
#
# The pages are server-side rendered (Next.js): the data is embedded in the HTML
# (as "flight" data), no API / login is needed. Some vendor pages do not embed
# their profile (only the <title> : "<name>, <profession> à <city>"), we keep
# them with that reduced information.

import DBInterface, HTTP, JSON, Gumbo
using Dates, Unicode

include("connect.jl")
include("common.jl")

function parse_commandline()
	s = ArgParseSettings()
	@add_arg_table s begin
	 "--only"
		 help = "What to import : all, groups (markets) or vendors (producers)."
		 arg_type = String
		 default = "all"
	 "--limit"
		 help = "Import at most this number of groups and of vendors (0 = no limit)."
		 arg_type = Int
		 default = 0
	 "--dry-run"
		 help = "Parse and print the producers, do not write in the database."
		 action = :store_true
	 "--scan"
		 help = "Also scan group ids (sitemap is not exhaustive), from --from."
		 action = :store_true
	 "--from"
		 help = "With --scan : first group id to scan."
		 arg_type = Int
		 default = 1
	 "--misses"
		 help = "With --scan : stop after this many consecutive unknown ids."
		 arg_type = Int
		 default = 200
	 "--delay"
		 help = "Seconds to wait between requests."
		 arg_type = Float64
		 default = 0.3
	end
	return parse_args(s)
end

const CAGETTE_URL = "https://app.cagette.net"

#### Categories : "A" (Alimentaire) + one letter

const CAGETTE_CATEGORIES_GROUP = "AG" # AMAP / Grossiste / Epicerie / Restaurant
# First matching rule wins, so order matters (ex: "Céréalière brasseuse" is a C).
const CAGETTE_PROFESSION_RULES = [
	r"apicult|\bmiel|\bruch" => "N",                                   # Apiculteurs (Miel)
	r"cereal|meunier|farine|pomme de terre" => "C",                    # Céréaliers
	r"lait|fromag" => "L",                                             # Fromagers (ou lait)
	r"boulang|patiss|charcut" => "X",                                  # Autres
	r"eleveu|avicult|porc|bovin|ovin|caprin|volaill|viande|\bœuf|\boeuf|boucher" => "2", # Eleveurs
	r"maraich|legum|horticult" => "M",                                 # Maraichers
	r"pecheu|poisson|pisci|conchyl|ostrei|mytili|crevett" => "P",      # Poisson / Fruits de mer
	r"arboricult|fruit|verger|vigneron|viticult|brasseu|cidr|\bjus\b|boisson|\bvins?\b|biere|distill" => "F", # Fruit, boissons
	r"amap|grossiste|epicerie|restaurant|traiteur|revendeur" => "G",   # AMAP / Grossiste / ...
]
function cagette_category(profession::Union{Missing, AbstractString})::String
	ismissing(profession) && return "AX"
	p = lowercase(Unicode.normalize(profession, stripmark=true))
	for (rule, letter) in CAGETTE_PROFESSION_RULES
		occursin(rule, p) && return "A"*letter
	end
	"AX" # Autres (mushrooms, saffron, oils, ... and everything we do not know)
end

#### HTTP / flight data

function cagette_get(url::AbstractString)::Union{String, Nothing}
	response = HTTP.get(url; status_exception=false, read_idle_timeout=30, retries=3)
	response.status == 200 ? String(response.body) : nothing
end

# Index of the closing quote of the JSON string opening at s[open].
function cagette_string_end(s::String, open::Int)::Int
	i = open + 1
	n = ncodeunits(s)
	while i <= n
		c = codeunit(s, i)
		if c == UInt8('\\')
			i += 2
		elseif c == UInt8('"')
			return i
		else
			i += 1
		end
	end
	0
end

# The page data is in `self.__next_f.push([1,"<json string>"])` scripts :
# decode and concatenate them to get the real (readable) stream.
function cagette_flight(html::String)::String
	marker = "self.__next_f.push([1,\""
	io = IOBuffer()
	pos = 1
	while (r = findnext(marker, html, pos)) !== nothing
		open = last(r)
		close = cagette_string_end(html, open)
		close == 0 && break
		write(io, JSON.parse(html[open:close]))
		pos = close + 1
	end
	String(take!(io))
end

# JSON object starting at s[start] == '{' (string aware).
function cagette_json_object(s::String, start::Int)::String
	depth = 0
	inString = false
	i = start
	n = ncodeunits(s)
	while i <= n
		c = codeunit(s, i)
		if inString
			if c == UInt8('\\')
				i += 1
			elseif c == UInt8('"')
				inString = false
			end
		elseif c == UInt8('"')
			inString = true
		elseif c == UInt8('{')
			depth += 1
		elseif c == UInt8('}')
			depth -= 1
			depth == 0 && return s[start:i]
		end
		i += 1
	end
	error("unbalanced JSON object")
end

# First JSON object following `marker` (ex: "\"place\":{") in the flight stream.
function cagette_find_object(flight::String, marker::String)::Union{AbstractDict, Nothing}
	r = findfirst(marker, flight)
	isnothing(r) && return nothing
	JSON.parse(cagette_json_object(flight, findnext('{', flight, first(r))))
end

# JSON string value following `key` (ex: "\"og:title\",\"content\":").
function cagette_find_string(flight::String, key::String)::Union{String, Nothing}
	r = findfirst(key*"\"", flight)
	isnothing(r) && return nothing
	open = last(r)
	close = cagette_string_end(flight, open)
	close == 0 && return nothing
	JSON.parse(flight[open:close])
end

# Long texts are not inline : "$88" refers to the row `88:T<hex length>,<text>`.
function cagette_resolve(flight::String, value)::Union{String, Missing}
	value isa AbstractString || return missing
	if startswith(value, "\$") && match(r"^\$[0-9a-f]+$", value) !== nothing
		m = match(Regex("(?:^|\\n)"*value[2:end]*":T([0-9a-f]+),"), flight)
		isnothing(m) && return missing
		len = parse(Int, m.captures[1]; base=16)
		from = m.offset + ncodeunits(m.match)
		to = min(from + len - 1, ncodeunits(flight))
		return String(codeunits(flight)[from:to])
	end
	String(value)
end

function cagette_html_to_text(html)::Union{String, Missing}
	ismissing(html) && return missing
	# Gumbo.text neither separates blocks ("</p><p>" would give "word.Word") nor
	# keeps blank text nodes, so mark the block ends with a visible separator.
	html = replace(html, r"(</(?:p|h[1-6]|li|div|ul|ol|blockquote)>|<br\s*/?>)"i => m -> m*"\uE000")
	text = replace(Gumbo.text(Gumbo.parsehtml(html).root), '\uE000' => ' ')
	text = strip(replace(text, r"\s+" => " "))
	text == "" ? missing : String(text)
end

cagette_str(x)::Union{String, Missing} =
	(x isa AbstractString && strip(x) != "") ? String(strip(x)) : missing

function cagette_website(url)::Union{String, Missing}
	url = cagette_str(url)
	(ismissing(url) || occursin(r"\s", url)) && return missing
	occursin(r"^https?://"i, url) ? url : "https://"*url
end

#### Geocoding (the vendor pages have no coordinates)

# Returns (lat, lon, score) or nothing.
function cagette_geocode(address::Union{String, Missing}, postCode::Integer, city::String)
	if !ismissing(address)
		lat, lon, score, _ = OpenProduct.getXYFromAddress2(address*" "*string(postCode)*" "*city)
		(lat > 0 && score >= 0.5) && return (lat, lon, score)
	end
	lat, lon, score, _ = OpenProduct.getXYFromAddress2(string(postCode)*" "*city)
	# Only the commune centre : not a precise position.
	lat > 0 ? (lat, lon, min(score, 0.3)) : nothing
end

#### Markets : /group/<id>

# Returns the OpenProductProducer of a Cagette group, or missing if the group
# does not exist / has no (public) place.
# An unknown id does NOT return a 404 (HTTP 200 + generic page), so a group
# "exists" only if we find its `place` in the page.
function parse_cagette_group(id::Int)::Union{OpenProductProducer, Missing}
	url = CAGETTE_URL*"/group/"*string(id)
	html = cagette_get(url)
	isnothing(html) && return missing
	flight = cagette_flight(html)

	place = cagette_find_object(flight, "\"place\":{")
	title = cagette_find_string(flight, "\"og:title\",\"content\":")
	(isnothing(place) || isnothing(title)) && return missing
	name = replace(title, r" \| Cagette\.net$" => "")
	(get(place, "lat", nothing) isa Real && get(place, "lng", nothing) isa Real) || return missing

	city = cagette_str(get(place, "city", nothing))
	postCode = tryparse(Int32, string(get(place, "zipCode", "")))
	(ismissing(city) || isnothing(postCode)) && return missing
	address = join(skipmissing([cagette_str(get(place, "address1", nothing)), cagette_str(get(place, "address2", nothing))]), " ")

	# <title> looks like "<name>, marché de producteurs à <city>, le vendredi | Cagette.net"
	openingHours = missing
	mDay = match(r", le (lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche) \|", html)
	isnothing(mDay) || (openingHours = uppercasefirst(mDay.captures[1]))

	mImage = match(r"\"src\":\"([^\"]+)\",\"alt\":\"Logo de", flight)
	imageurl = isnothing(mImage) ? missing : String(mImage.captures[1])

	placeName = cagette_str(get(place, "name", nothing))
	text = ismissing(placeName) ? name : name*" - "*placeName

	OpenProductProducer(
		Float64(place["lat"]), Float64(place["lng"]), 1.0, name, missing, missing, city, postCode,
		address, missing, missing, missing, missing, Union{Missing, String}[url],
		"Marché Cagette", text, CAGETTE_URL, imageurl, openingHours, CAGETTE_CATEGORIES_GROUP,
		missing, missing, now(), 0
	)
end

#### Producers : /<slug>

# Returns the OpenProductProducer of a Cagette vendor, or missing if we can not
# get / locate it.
function parse_cagette_vendor(slug::String)::Union{OpenProductProducer, Missing}
	url = CAGETTE_URL*"/"*slug
	html = cagette_get(url)
	isnothing(html) && return missing
	flight = cagette_flight(html)
	vendor = cagette_find_object(flight, "\"vendor\":{\"id\":") # Not the "vendor" translation keys

	name = profession = city = address = postCode = siret = missing
	firstname = lastname = imageurl = missing
	foreignZip = false # Zip code that is not a french one : do not locate it with a french service.
	websites = Union{Missing, String}[]
	texts = String[]

	if !isnothing(vendor)
		name = cagette_str(get(vendor, "name", nothing))
		profession = cagette_str(get(vendor, "profession", nothing))
		city = cagette_str(get(vendor, "city", nothing))
		address = cagette_str(get(vendor, "address1", nothing))
		# "[ND]" = hidden by the vendor (non diffusible)
		(!ismissing(address) && occursin("[ND]", address)) && (address = missing)
		zipStr = cagette_str(get(vendor, "zipCode", nothing))
		if ismissing(zipStr) || occursin("[ND]", zipStr)
			# unknown : located from the city only
		elseif occursin(r"^[0-9]{5}$", zipStr)
			postCode = parse(Int32, zipStr)
		else
			foreignZip = true
		end
		siretStr = cagette_str(get(vendor, "companyNumber", nothing))
		if !ismissing(siretStr)
			siretStr = replace(siretStr, r"\s" => "")
			occursin(r"^[0-9]{14}$", siretStr) && (siret = siretStr)
		end
		people = cagette_str(get(vendor, "peopleName", nothing))
		if !ismissing(people)
			parts = split(people, " "; limit=2)
			firstname = String(parts[1])
			length(parts) > 1 && (lastname = String(parts[2]))
		end
		imageurl = cagette_str(get(vendor, "imageUrl", nothing))
		push!(websites, cagette_website(get(vendor, "linkUrl", nothing)))
		desc = cagette_str(get(vendor, "desc", nothing))
		ismissing(desc) || push!(texts, desc)
		longDesc = cagette_html_to_text(cagette_resolve(flight, get(vendor, "longDesc", nothing)))
		(ismissing(longDesc) || longDesc in texts) || push!(texts, longDesc)
		offCagette = cagette_html_to_text(cagette_resolve(flight, get(vendor, "offCagette", nothing)))
		ismissing(offCagette) || push!(texts, "Retrouvez-nous aussi : "*offCagette)
	end

	# Reduced information, available in every vendor page : "<name>, <profession> à <city> | Cagette.net"
	if ismissing(name) || ismissing(city)
		title = cagette_find_string(flight, "\"og:title\",\"content\":")
		isnothing(title) && return missing
		m = match(r"^(.*), ([^,]*?) à (.*?) \| Cagette\.net$", title)
		isnothing(m) && return missing
		ismissing(name) && (name = cagette_str(m.captures[1]))
		ismissing(profession) && (profession = cagette_str(m.captures[2]))
		ismissing(city) && (city = cagette_str(m.captures[3]))
	end
	(ismissing(name) || ismissing(city)) && return missing
	push!(websites, url) # the Cagette page of the vendor (always available)
	websites = unique(filter(!ismissing, websites))[1:min(end, 3)]

	pos = nothing
	if !ismissing(postCode)
		pos = cagette_geocode(address, postCode, city)
	elseif !foreignZip
		# Reduced information (title only, or hidden/empty address) : only the
		# city is known, so the position is the commune centre.
		lat, lon, score, postCode_, _ = OpenProduct.getXYFromAddress2(city)
		lat > 0 && (pos = (lat, lon, min(score, 0.3)); postCode = Int32(postCode_))
	end
	if isnothing(pos)
		println("WARNING : no coordinates for ", url, " (", city, ")")
		return missing
	end

	if isempty(texts)
		text = ismissing(profession) ? name : name*", "*lowercase(profession)*" à "*city
	else
		text = join(texts, "\n\n")
	end
	shortDescription = ismissing(profession) ? "Producteur Cagette" : profession

	OpenProductProducer(
		Float64(pos[1]), Float64(pos[2]), Float64(pos[3]), name, firstname, lastname, city, postCode,
		ismissing(address) ? "" : address, missing, missing, siret, missing, websites,
		shortDescription, text, CAGETTE_URL, imageurl, missing, cagette_category(profession),
		missing, missing, now(), 0
	)
end

#### Crawl

# Returns (market ids, vendor slugs) found in the sitemap.
function cagette_sitemap()
	xml = cagette_get(CAGETTE_URL*"/sitemap.xml")
	isnothing(xml) && error("Can not read "*CAGETTE_URL*"/sitemap.xml")
	groups = Int[]
	vendors = String[]
	for m in eachmatch(r"<loc>\s*([^<\s]+)\s*</loc>", xml)
		path = strip(replace(m.captures[1], CAGETTE_URL => ""; count=1), '/')
		mGroup = match(r"^group/([0-9]+)$", path)
		if !isnothing(mGroup)
			push!(groups, parse(Int, mGroup.captures[1]))
		elseif path != "" && !occursin('/', path) && !(path in ("app", "map"))
			push!(vendors, path)
		end
	end
	sort!(unique!(groups)), unique!(vendors)
end

# Parse and insert one page, never throws (one bad page must not stop the crawl).
# Returns true if the page is a producer/market.
function cagette_import(parser::Function, key, delay::Float64, dryRun::Bool)::Bool
	producer = missing
	try
		producer = parser(key)
		if !ismissing(producer)
			if dryRun
				println(producer)
			else
				id = insertOnDuplicateUpdate(importer_db(Dict("dry-run" => dryRun)), producer)
				id <= 0 && println("Fail insert producer : ", producer)
			end
		end
	catch err
		println("ERROR cagette ", key, " : ", err)
	end
	sleep(delay)
	!ismissing(producer)
end

function crawl_cagette(args)
	only = args["only"]
	only in ("all", "groups", "vendors") || error("--only must be all, groups or vendors")
	delay = args["delay"]
	dryRun = args["dry-run"]
	limit(list) = args["limit"] > 0 ? list[1:min(end, args["limit"])] : list

	groups, vendors = cagette_sitemap()
	println("Sitemap : ", length(groups), " markets, ", length(vendors), " producers.")

	if only != "vendors"
		done = Set{Int}()
		list = limit(groups)
		for (i, id) in enumerate(list)
			println("[", i, "/", length(list), "] market ", id)
			cagette_import(parse_cagette_group, id, delay, dryRun)
			push!(done, id)
		end
		if args["scan"]
			misses = 0
			id = args["from"]
			while misses < args["misses"]
				if !(id in done)
					found = cagette_import(parse_cagette_group, id, delay, dryRun)
					println("scan market ", id, found ? " : found" : "")
					misses = found ? 0 : misses + 1
				end
				id += 1
			end
			println("Scan done, last id tried ", id-1)
		end
	end
	if only != "groups"
		list = limit(vendors)
		nb = 0
		for (i, slug) in enumerate(list)
			println("[", i, "/", length(list), "] producer ", slug)
			cagette_import(parse_cagette_vendor, slug, delay, dryRun) && (nb += 1)
		end
		println(nb, "/", length(list), " producers imported.")
	end
end

args = parse_commandline()
crawl_cagette(args)

# parse_cagette_group(19572)
# parse_cagette_vendor("zitoun")

isnothing(_IMPORTER_DB[]) || DBInterface.close!(_IMPORTER_DB[])

exit()
