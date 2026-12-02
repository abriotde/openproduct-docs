#!/usr/bin/env julia

######### https://www.fraisetlocal.fr ##############
# "Frais et local" (Ministère de l'Agriculture) aggregates the producers of ~20 partner platforms
# (Bienvenue à la ferme, local.bio, BioToutCourt, Pourdebon, ...).
# The site is a SvelteKit front end over an OpenDataSoft dataset, readable without key :
#   /api/explore/v2.1/catalog/datasets/flux-toutes-plateformes/exports/json
# one request gives all the records (name, description, address, GPS position, product families,
# partner platform and the URL of the producer on that platform).
# No phone, e-mail nor own web site : the website is the page of the producer on the partner platform.
#
# By default only the records of category "Producteur" are imported (not the "Point de vente" :
# pick-up points, lockers, ...; see --points-de-vente), and the platform Mangeons-Local.BZH is
# skipped : it is imported with better data by parse_mangeonslocal.jl.
# Nothing is written in the database without --apply.
#
# Categories : the product families of the site are converted to "A"+X (same letters as
# parse_mangeonslocal.jl). A producer in several families gets the most frequent letter
# (first one if tie), the families without letter ("Épicerie", ...) only if there is nothing else.

import DBInterface, HTTP, JSON, URIs
using Dates

include("connect.jl")
include("common.jl")

const FRAISETLOCAL_URL = "https://www.fraisetlocal.fr"
const FRAISETLOCAL_DATASET = FRAISETLOCAL_URL*"/api/explore/v2.1/catalog/datasets/flux-toutes-plateformes"
const FRAISETLOCAL_SKIPPED_PLATFORMS = ["Mangeons-Local.BZH"]
const FRAISETLOCAL_FIELDS = "nom,description,raison_sociale,adresse,code_postal,geolocalisation,familles_des_produits," *
	"nom_de_la_plateforme,url_sur_la_plateforme_partenaire,com_name,adresse_app,categorie,type_point_de_vente"

# Site product family => letter after "A" (Alimentaire)
const FRAISETLOCAL_FAMILIES = Dict(
	"Fruits & Légumes" => "M",
	"Viandes & Poissons" => "2",
	"Crèmerie" => "L",
	"Boissons alcoolisées & Jus" => "F",
	"Épicerie" => "X",
	"Produits non alimentaires" => "X",
)

nonempty(x) = (x === nothing || ismissing(x) || strip(string(x)) == "") ? missing : String(strip(string(x)))

# "A"+letter of the product families (see the header).
function fraisetlocal_category(families)::String
	letters = [get(FRAISETLOCAL_FAMILIES, string(f), "X") for f in something(families, [])]
	known = filter(l -> l != "X", letters)
	isempty(known) && return "AX"
	counts = Dict{String, Int}()
	for l in known
		counts[l] = get(counts, l, 0) + 1
	end
	best = maximum(values(counts))
	"A"*first(filter(l -> counts[l] == best, known))
end

# Returns the OpenProductProducer of a record, or missing if it can not be located.
function parse_fraisetlocal_item(item)
	name = nonempty(get(item, "nom", nothing))
	if ismissing(name)
		println("SKIP (no name) : ", get(item, "url_sur_la_plateforme_partenaire", "?"))
		return missing
	end
	url = nonempty(get(item, "url_sur_la_plateforme_partenaire", nothing))
	platform = nonempty(get(item, "nom_de_la_plateforme", nothing))

	# Position : given by the site, else located from the address
	geo = get(item, "geolocalisation", nothing)
	lat = lon = 0.0
	if geo isa AbstractDict && get(geo, "lat", nothing) isa Real && get(geo, "lon", nothing) isa Real
		lat = Float64(geo["lat"])
		lon = Float64(geo["lon"])
	end
	address = nonempty(get(item, "adresse", nothing))
	postCode = postcode_int32(get(item, "code_postal", nothing))
	city = nonempty(get(item, "com_name", nothing))
	if ismissing(city)
		m = match(r"^.*/\s*(.+?)\s*\(\d{5}\)\s*$", string(get(item, "adresse_app", "")))
		isnothing(m) || (city = nonempty(m.captures[1]))
	end
	if lat == 0 || lon == 0
		if ismissing(address)
			println("SKIP (no position, no address) : ", name, " ", url)
			return missing
		end
		lat, lon, _, postCode_, city_, address_ = OpenProduct.getXYFromAddress2(
			join(skipmissing([address, ismissing(postCode) ? missing : string(postCode), city]), " "))
		if lat == 0
			println("SKIP (geocoding failed) : ", name, " ", address, " ", url)
			return missing
		end
		ismissing(postCode) && (postCode = postcode_int32(postCode_))
		ismissing(city) && (city = nonempty(city_))
	end
	if ismissing(city) || ismissing(postCode)
		# city / zip from the position
		_, _, _, postCode_, city_, _ = OpenProduct.getAddressFromXY(lat, lon)
		ismissing(city) && (city = nonempty(city_))
		ismissing(postCode) && (postCode = postcode_int32(postCode_))
	end
	if ismissing(city) || ismissing(postCode)
		println("SKIP (no city / zip) : ", name, " ", url)
		return missing
	end

	# Texts
	families = get(item, "familles_des_produits", nothing)
	texts = String[]
	description = nonempty(get(item, "description", nothing))
	ismissing(description) || push!(texts, description)
	company = nonempty(get(item, "raison_sociale", nothing))
	(ismissing(company) || lowercase(company) == lowercase(name)) || push!(texts, "Raison sociale : "*company)
	families isa AbstractVector && !isempty(families) && push!(texts, "Produits : "*join(string.(families), ", "))
	ismissing(platform) || push!(texts, "Source : "*platform*" (via fraisetlocal.fr)")
	kind = nonempty(get(item, "type_point_de_vente", nothing))
	websites = Union{Missing, String}[]
	ismissing(url) || push!(websites, url)

	OpenProductProducer(
		lat, lon, 0.9, name, missing, missing, city, postCode,
		ismissing(address) ? "" : address, missing, missing, missing, missing, websites,
		ismissing(kind) ? "Producteur" : kind, join(texts, "\n\n"), FRAISETLOCAL_URL, missing, missing, fraisetlocal_category(families),
		missing, missing, now(), 0
	)
end

args = importer_args("Import the producers of fraisetlocal.fr (flux-toutes-plateformes dataset). Nothing is written without --apply.";
	extra = function (s)
		@add_arg_table! s begin
			"--apply"
				help = "Write in the database (default: dry run, the producers are only parsed and printed)."
				action = :store_true
			"--platform"
				help = "Import only the records of this partner platform (ex: \"Pourdebon\")."
				arg_type = String
				default = ""
			"--points-de-vente"
				help = "Import also the \"Point de vente\" records (pick-up points, lockers, ...), not only the producers."
				action = :store_true
		end
	end)
args["dry-run"] = !args["apply"] # the dry run is the default
println(args["apply"] ? "MODE: APPLY (DB will be updated)" : "MODE: DRY RUN (use --apply to update DB)")

query = "?limit=-1&select=" * URIs.escapeuri(FRAISETLOCAL_FIELDS)
args["points-de-vente"] || (query *= "&where=" * URIs.escapeuri("categorie=\"Producteur\""))
url = FRAISETLOCAL_DATASET * "/exports/json" * query
body = http_get(url; timeout=180)
isnothing(body) && importer_fail("Can not read " * url)
items = JSON.parse(body)
println(length(items), " records from fraisetlocal.fr")

if args["platform"] != ""
	filter!(it -> get(it, "nom_de_la_plateforme", nothing) == args["platform"], items)
else
	filter!(it -> !(get(it, "nom_de_la_plateforme", nothing) in FRAISETLOCAL_SKIPPED_PLATFORMS), items)
end
println(length(items), " records to import", args["platform"] == "" ? " (without " * join(FRAISETLOCAL_SKIPPED_PLATFORMS, ", ") * ")" : "")
import_producers("fraisetlocal", items, parse_fraisetlocal_item, args)
