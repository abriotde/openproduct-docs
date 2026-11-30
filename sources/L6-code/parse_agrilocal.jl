#!/bin/env julia

######### https://cotesdarmor.fr/actualites/une-carte-pour-consommer-local #############
# Reads the local file ../agrilocal.json (GoGoCarto export, downloaded once from
# https://agrilocal22.gogocarto.fr/api/elements?bounds=-3.85071,48.08909,-1.7276,49.12422 ...).

import JSON
using Dates

include("connect.jl")
include("common.jl")

const AGRILOCAL_FILE = joinpath(@__DIR__, "..", "agrilocal.json")

nonempty(x) = (x === nothing || ismissing(x) || strip(string(x)) == "") ? missing : String(strip(string(x)))

function parse_agrilocal_item(producer)
	geo = producer["geo"]
	address = producer["address"]
	lat = Float64(geo["latitude"])
	lon = Float64(geo["longitude"])
	postCode = tryparse(Int32, string(get(address, "postalCode", "")))
	isnothing(postCode) && error("bad postal code")
	website = nonempty(get(producer, "site_internet", get(producer, "page_facebook", missing)))
	websites = Union{Missing, String}[]
	ismissing(website) || push!(websites, website)
	phone = nonempty(get(producer, "telephone", get(producer, "mobile", missing)))
	OpenProductProducer(
		lat, lon, 1.0, producer["name"], missing, missing, nonempty(get(address, "addressLocality", missing)), postCode,
		nonempty(get(address, "customFormatedAddress", missing)), phone, missing, nonempty(get(producer, "siret", missing)), nonempty(get(producer, "email", missing)), websites,
		missing, nonempty(get(producer, "description", missing)), "agrilocal22.gogocarto.fr", missing,
		nonempty(get(producer, "precisions_sur_les_diffentes_ventes", missing)), "A",
		missing, missing, now(), 0
	)
end

args = importer_args("Import the Agrilocal 22 producers from ../agrilocal.json.")
isfile(AGRILOCAL_FILE) || error("Missing local file " * AGRILOCAL_FILE)
items = JSON.parse(read(AGRILOCAL_FILE, String))["data"]
import_producers("agrilocal", items, parse_agrilocal_item, args)
