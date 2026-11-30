#!/usr/local/bin/julia

######### Entreprises du patrimoine vivant (EPV) #############
# Open data CSV, one line per company with the position of its establishment :
# https://data.economie.gouv.fr/api/explore/v2.1/catalog/datasets/entreprises-du-patrimoine-vivant-epv/exports/csv?lang=fr&timezone=Europe%2FParis&use_labels=true&delimiter=%3B
# Columns : Raison sociale;SIRET;Code NAF;Libellé NAF;Région;Date de labellisation;Date de fin de labellisation;Univers;geolocetablissement

using Dates

include("connect.jl")
include("common.jl")

const EPV_URL = "https://data.economie.gouv.fr/api/explore/v2.1/catalog/datasets/entreprises-du-patrimoine-vivant-epv/exports/csv?lang=fr&timezone=Europe%2FParis&use_labels=true&delimiter=%3B"

categoriesByUnivers = Dict(
	"Gastronomie" => "A",
	"Culture et Communication" => "",
	"Equipements Industriels, Médicaux, Mécaniques" => "",
	"Ameublement et Décoration" => "O0",
	"Architecture et Patrimoine Bâti" => "OU",
	"Architecture et Patrimoine bâti" => "OU",
	"Mode et beauté" => "OB",
	"Loisirs et Transports" => "OU",
	"Arts de la table" => "OQ",
	"Fournitures, Équipements et Matériaux" => "O",
	"Sports et Activités de plein air" => "",
	"Musique" => "O5",
)

# The dataset changes the case of the universes (e.g. "décoration"): compare in lower case.
categoriesByUniversLower = Dict(lowercase(k) => v for (k, v) in categoriesByUnivers)

# Minimal CSV reader (CSV.jl / DataFrames.jl are not installed): header => value rows.
# Handles quoted fields ("" is a quote, delimiter and line breaks allowed inside quotes).
function read_csv_rows(body::AbstractString; delim=';')::Vector{Dict{String, String}}
	records = Vector{Vector{String}}()
	row = String[]; field = IOBuffer(); inq = false
	chars = collect(replace(body, "\r\n" => "\n"))
	i = 1
	while i <= length(chars)
		c = chars[i]
		if inq
			if c == '"'
				if i < length(chars) && chars[i+1] == '"'
					write(field, '"'); i += 1
				else
					inq = false
				end
			else
				write(field, c)
			end
		elseif c == '"'
			inq = true
		elseif c == delim
			push!(row, String(take!(field)))
		elseif c == '\n'
			push!(row, String(take!(field)))
			push!(records, row); row = String[]
		else
			write(field, c)
		end
		i += 1
	end
	if position(field) > 0 || !isempty(row)
		push!(row, String(take!(field))); push!(records, row)
	end
	isempty(records) && return Dict{String, String}[]
	header = [lstrip(h, '\ufeff') for h in records[1]]
	[Dict(zip(header, r)) for r in records[2:end] if length(r) == length(header)]
end

# One CSV line => OpenProductProducer, or missing if the category is not imported.
function parse_epv_producer(producer)
	coordonnates = split(string(producer["geolocetablissement"]), ",")
	lat = parse(Float64, strip(coordonnates[1]))
	lon = parse(Float64, strip(coordonnates[2]))
	_, _, score, postcode, city, address = OpenProduct.getAddressFromXY(lat, lon)
	if city == ""
		println("WARNING : No address found for producer ", producer["SIRET"])
		city = string(producer["Région"])
		address = string(producer["Région"])
		postcode = 1111
		score = 0.0
	end
	postcode = postcode isa AbstractString ? parse(Int32, postcode) : Int32(postcode)
	univers = string(producer["Univers"])
	categorie = ""
	for uni in split(univers, ';')
		uni = strip(uni)
		categorie = get(categoriesByUniversLower, lowercase(uni), "_")
		categorie == "_" && error("Unknown univers '" * uni * "' for producer SIRET=" * string(producer["SIRET"]))
		categorie != "" && break
	end
	categorie == "" && return missing
	site = strip(get(producer, "Site internet", ""))
	websites = Union{Missing, String}[]
	site == "" || push!(websites, occursin(r"^https?://"i, site) ? String(site) : "https://" * site)
	OpenProductProducer(
		lat, lon, score, string(producer["Raison sociale"]), missing, missing,
		string(city), postcode, string(address),
		missing, missing, string(producer["SIRET"]), missing, websites,
		univers, string(producer["Libellé NAF"]), missing, missing, missing, categorie,
		missing, missing, now(), 0
	)
end

args = importer_args("Import the Entreprises du Patrimoine Vivant (open data CSV).")
body = http_get(EPV_URL; timeout=120)
isnothing(body) && (println("ERROR : can not download ", EPV_URL); exit(1))
import_producers("epv", read_csv_rows(body), parse_epv_producer, args; forceInsert=true)
