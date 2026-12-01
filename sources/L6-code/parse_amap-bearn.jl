#!/usr/bin/env -S julia --startup=no

######### https://www.amap-bearn.fr : list of the AMAP (PDF) #############
# The list is a 4-page PDF (2 columns) : https://www.amap-bearn.fr/wp-content/uploads/sites/140/2026/11/liste-AMAP-2026.pdf
# Text is extracted with `pdftotext` (poppler-utils, external program). Each AMAP is a block :
#   CITY / Amap name / schedule lines / place lines / web site
# The extraction reorders some blocks and splits letters ("A R T I G U E L O U TA N"), see amap_bearn_records().
# The AMAP have no coordinates : the position is the street (if a numbered one is given) or the commune centre
# (score <= 0.3), searched in the Pyrénées-Atlantiques (postcode 64).

import HTTP, JSON, URIs
using Dates

include("connect.jl")
include("common.jl")

const AMAP_BEARN_PDF = "https://www.amap-bearn.fr/wp-content/uploads/sites/140/2026/11/liste-AMAP-2026.pdf"
const AMAP_BEARN_SITE = "https://www.amap-bearn.fr"
const AMAP_BEARN_DAYS = r"(lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|tous les|d[ée]marrage|\d\s?h\d*|mi novembre)"i
const AMAP_BEARN_WEBSITE = r"^[a-z0-9._\-/]+\.(fr|com|org|net|eu)(/\S*)?$"i

nonempty(x) = (ismissing(x) || x === nothing || strip(string(x)) == "") ? missing : String(strip(string(x)))

# PDF extraction splits letters with spaces ("A R T I G U E L O U TA N", "PA U", "f r") : mostly 1-2 letter tokens.
function amap_bearn_unspace(line::AbstractString)::String
	tokens = split(strip(line))
	length(tokens) >= 2 && count(t -> length(t) <= 2, tokens) >= 0.7 * length(tokens) && return join(tokens)
	String(strip(line))
end

# Ligature artifact of the PDF : "f ronton" => "fronton", "f ree.f r" => "free.fr".
amap_bearn_fix(line::AbstractString) = String(replace(line, r"\bf (?=[a-z])" => "f"))

# Words of a name glued by the extraction ("AmapPauTiron") => "Amap Pau Tiron".
amap_bearn_unglue(s::AbstractString) = String(strip(replace(s, r"(?<=[a-zà-ÿ])(?=[A-Z])" => " ")))

# Web site on several lines ("amap-sauveterre-debearn." + "over-blog.com"), extraction artifacts removed.
function amap_bearn_website(lines)::Tuple{Union{Missing,String}, Vector{String}}
	rest = String[]
	site = ""
	for line in lines
		compact = replace(replace(line, r"\.f\s?r(?:ee\.f\s?r)?"i => m -> replace(m, " " => "")), " " => "")
		if site != "" && (endswith(site, "/") || endswith(site, "."))
			site *= compact
		elseif occursin(AMAP_BEARN_WEBSITE, compact) || ((endswith(compact, "/") || endswith(compact, ".")) && occursin(r"^[a-z0-9._\-/]+$"i, compact) && occursin(r"[a-z]", compact) && compact == lowercase(compact) && length(compact) > 5)
			site = compact
		else
			push!(rest, line)
		end
	end
	site == "" ? missing : "https://" * site, rest
end

# Records of the PDF : Dict(:city, :name, :schedule, :place, :website). Blocks are separated by blank lines.
function amap_bearn_records(text::AbstractString)
	chunks = [filter(!isempty, strip.(split(replace(chunk, '\f' => ""), "\n"))) for chunk in split(text, r"\n\s*\n")]
	records = Dict{Symbol, Any}[]
	orphanCities = String[]
	orphanSites = String[]
	pending = nothing
	for lines in filter(!isempty, chunks)
		lines = amap_bearn_fix.(amap_bearn_unspace.(lines))
		isName(l) = occursin(r"amap"i, l) && !occursin(AMAP_BEARN_DAYS, l) && !occursin(AMAP_BEARN_WEBSITE, replace(l, " " => ""))
		i = findfirst(isName, lines)
		if !isnothing(i) && i <= 3 && !(i > 1 && any(l -> occursin(AMAP_BEARN_DAYS, l), lines[1:i-1])) # title block : [CITY lines] + name lines [+ schedule]
			headers = lines[1:i-1]
			# "PAU / OGEU LES BAINS" : a stray city of another block, then the city. "SAUVETERRE DE / BEARN" is one city.
			while length(headers) > 1 && !occursin(r"\b(DE|DU|LE|LA|LES|SUR|EN|D')$"i, headers[1])
				push!(orphanCities, popfirst!(headers))
			end
			city = isempty(headers) ? missing : join(headers, " ")
			j = something(findfirst(l -> occursin(AMAP_BEARN_DAYS, l), lines[i:end]), length(lines) - i + 2) + i - 1 # first schedule line
			name = amap_bearn_unglue(join(lines[i:j-1], " "))
			pending = Dict{Symbol, Any}(:city => city, :name => name, :schedule => lines[j:end], :place => String[], :website => missing)
			push!(records, pending)
		elseif any(l -> occursin(AMAP_BEARN_DAYS, l), lines) && !isnothing(pending) # detail block
			site, rest = amap_bearn_website(lines)
			ismissing(site) || (pending[:website] = site)
			inSchedule = true
			for l in rest
				if inSchedule && occursin(AMAP_BEARN_DAYS, l)
					push!(pending[:schedule], l)
				else
					inSchedule = false
					push!(pending[:place], l)
				end
			end
			pending = nothing
		elseif length(lines) == 1 && occursin(AMAP_BEARN_WEBSITE, replace(lines[1], " " => "")) # web site alone
			push!(orphanSites, replace(lines[1], " " => ""))
		elseif length(lines) <= 2 && all(l -> l == uppercase(l) || occursin(r"^[A-Z][a-zà-ÿ]+$", l), lines) # city alone
			push!(orphanCities, join(lines, " "))
		end
	end
	for site in orphanSites # web site of another block : the one whose city/name is in the address
		compact = lowercase(site)
		for r in records
			ismissing(r[:website]) || continue
			key = lowercase(replace(String(coalesce(r[:city], "")), r"[^A-Za-z]" => ""))
			if key != "" && occursin(key, replace(compact, r"[^a-z]" => ""))
				r[:website] = "https://" * site
				break
			end
		end
	end
	for r in records
		if ismissing(r[:city]) # city block was displaced : use the name, else a stray city
			derived = strip(replace(r[:name], r"^(amap|monamap)\s+(de\s+|du\s+|d')?"i => ""))
			r[:city] = derived
			compact(x) = lowercase(replace(String(x), r"[^A-Za-z]" => ""))
			r[:orphans] = [c for c in orphanCities if !any(o -> !ismissing(o[:city]) && compact(o[:name]) == "amap" * compact(c) || compact(o[:name]) == compact(c) || endswith(compact(o[:name]), compact(c)), records)]
		end
	end
	records
end

# Position in Pyrénées-Atlantiques (BAN search, biased to Pau). Returns (lat, lon, score, postcode, city, address) or nothing.
function amap_bearn_locate(query::AbstractString, type::AbstractString="")
	url = "https://api-adresse.data.gouv.fr/search/?q=" * URIs.escapeuri(query) * "&lat=43.3&lon=-0.37&limit=5" * (isempty(type) ? "" : "&type=" * type)
	body = http_get(url)
	isnothing(body) && return nothing
	for f in JSON.parse(body)["features"]
		p = f["properties"]
		startswith(string(get(p, "postcode", "")), "64") || continue
		c = f["geometry"]["coordinates"]
		return (Float64(c[2]), Float64(c[1]), Float64(p["score"]), parse(Int32, p["postcode"]), string(p["city"]), string(get(p, "name", "")))
	end
	nothing
end

function parse_amapBearn_record(r)
	city = titlecase(lowercase(r[:city]))
	street = findfirst(l -> occursin(r"^\d+\s*(bis\s+)?(rue|avenue|route|chemin|place|all[ée]e|boulevard|impasse)"i, l), r[:place])
	pos = isnothing(street) ? nothing : amap_bearn_locate(r[:place][street] * ", " * city, "housenumber")
	if isnothing(pos)
		pos = amap_bearn_locate(city, "municipality")
		isnothing(pos) && for alt in get(r, :orphans, String[]) # displaced city header
			pos = amap_bearn_locate(titlecase(lowercase(alt)), "municipality")
			isnothing(pos) || break
		end
		words = split(city)
		while isnothing(pos) && length(words) > 1 # "Lons Le Perlic" => "Lons"
			pop!(words)
			pos = amap_bearn_locate(join(words, " "), "municipality")
		end
		isnothing(pos) && error("can not locate " * city)
		pos = (pos[1], pos[2], min(pos[3], 0.3), pos[4], pos[5], "") # commune centre only
	end
	lat, lon, score, postCode, cityBAN, address = pos
	place = isempty(r[:place]) ? missing : join(r[:place], ", ")
	websites = Union{Missing, String}[AMAP_BEARN_SITE]
	ismissing(r[:website]) || pushfirst!(websites, r[:website])
	schedule = isempty(r[:schedule]) ? missing : join(r[:schedule], ", ")
	text = "AMAP du Béarn" * (ismissing(schedule) ? "" : ". Distribution : " * schedule) * (ismissing(place) ? "" : ", " * place) * "."
	OpenProductProducer(
		lat, lon, score, r[:name], missing, missing, cityBAN, postCode,
		isempty(address) ? "" : address, missing, missing, missing, missing, websites,
		missing, text, "AMAP", missing, schedule, "AG", # Only AMAP here
		missing, missing, now(), 0
	)
end

args = importer_args("Import the AMAP of Béarn (amap-bearn.fr, PDF list read with pdftotext).")
Sys.which("pdftotext") === nothing && importer_fail("pdftotext (poppler-utils) is not installed")
body = HTTP.get(AMAP_BEARN_PDF; status_exception=false, request_timeout=60, retries=3)
body.status == 200 || importer_fail("Can not read " * AMAP_BEARN_PDF)
mktempdir() do dir
	pdf = joinpath(dir, "liste.pdf")
	write(pdf, body.body)
	text = read(`pdftotext $pdf -`, String)
	records = amap_bearn_records(text)
	isempty(records) && importer_fail("No AMAP found in " * AMAP_BEARN_PDF * " : the PDF layout has changed")
	import_producers("amap-bearn", records, parse_amapBearn_record, args; forceInsert=true)
end
