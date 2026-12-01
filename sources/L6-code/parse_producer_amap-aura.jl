#!/usr/bin/env -S julia --startup=no

######### https://amap-aura.org : AMAP of Auvergne-Rhone-Alpes (geoJSON) #############

import HTTP, JSON
using Dates

include("connect.jl")
include("common.jl")

const AMAP_AURA_URL = "https://amap-aura.org/wp-json/cap/v1/amaps?mode=geoJSON&filter=amap&cp=69,01,73,38,74,15,43,63,03,26,07,42"

nonempty(x) = (x === nothing || ismissing(x) || strip(string(x)) == "") ? missing : String(strip(string(x)))

function parse_amapAura_feature(data)
	data["type"] == "Feature" || error("Not a Feature")
	vals = data["properties"]
	# Only active AMAP ("attente" = waiting : not imported)
	state = vals["amapEtat"]
	state == "attente" && return missing
	((state != "fonctionnement" && state != "creation") || vals["type"] != "amap") && error("Not active producer : " * string(state))
	coord = vals["coordGps"]
	lat = parse(Float64, string(coord["latitude"]))
	lon = parse(Float64, string(coord["longitude"]))
	openingHours = ""
	for h in something(get(vals, "livraisonHoraires", nothing), [])
		openingHours *= h["saison"] * " : " * h["jour"] * ": " * h["debut"] * "-" * h["fin"] * "; "
	end
	description = "Production : "
	if vals["typeProduction"] !== nothing
		for p in vals["typeProduction"]
			p === nothing || (description *= ", " * p)
		end
	end
	addr = vals["adresse"]
	postCode = tryparse(Int32, string(addr["cp"]))
	isnothing(postCode) && error("bad postcode " * string(addr["cp"]))
	website = nonempty(OpenProduct.getKey(vals, ["url"], ""))
	websites = Union{Missing, String}[]
	ismissing(website) || push!(websites, website)
	OpenProductProducer(
		lat, lon, 0.9, vals["nom"], missing, missing, nonempty(addr["ville"]), postCode,
		nonempty(addr["rue"]), missing, missing, missing, nonempty(OpenProduct.getKey(vals, ["email"], "")), websites,
		"AMAP", description, "https://amap-aura.org", missing, nonempty(openingHours), "AG", # Only food product from that website
		missing, missing, now(), 0
	)
end

args = importer_args("Import the AMAP of Auvergne-Rhone-Alpes (amap-aura.org).")
body = http_get(AMAP_AURA_URL)
isnothing(body) && importer_fail("Can not read " * AMAP_AURA_URL)
import_producers("amap-aura", JSON.parse(body)["features"], parse_amapAura_feature, args; forceInsert=true)
