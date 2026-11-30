#!/usr/local/bin/julia
using ArgParse

######### https://<gogoid>.gogocarto.fr (default: herboristes) #############
# The GoGoCarto API https://<gogoid>.gogocarto.fr/api/elements.json?categories=
# returns every element with its details in one request.
# The custom fields (website, phone) are specific to the "herboristes" instance.

import HTTP, JSON
using Dates

include("connect.jl")
include("common.jl")

const GOGOCARTO_DAYS = Dict(
	"Mo" => "Lundi", "Tu" => "Mardi", "We" => "Mercredi", "Th" => "Jeudi",
	"Fr" => "Vendredi", "Sa" => "Samedi", "Su" => "Dimanche"
)
const GOGOCARTO_DAYS_ORDER = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]

# Non empty string, or missing (GoGoCarto gives "private" for hidden e-mails).
function gogocarto_str(x)::Union{String, Missing}
	x isa AbstractString || return missing
	s = strip(x)
	(s == "" || s == "private") ? missing : String(s)
end

# Returns the OpenProductProducer of an element of elements.json, or missing if it has no position/address.
function parse_gogocarto_element(gogoid::AbstractString, data)::Union{OpenProductProducer, Missing}
	name = gogocarto_str(get(data, "name", nothing))
	ismissing(name) && return missing
	geo = get(data, "geo", Dict())
	lat = get(geo, "latitude", nothing)
	lon = get(geo, "longitude", nothing)
	(lat isa Real && lon isa Real) || return missing
	addressDetails = get(data, "address", Dict())
	city = gogocarto_str(get(addressDetails, "addressLocality", nothing))
	postCode = tryparse(Int32, string(get(addressDetails, "postalCode", "")))
	(ismissing(city) || isnothing(postCode)) && return missing
	address = strip(string(get(addressDetails, "streetNumber", ""), " ", get(addressDetails, "streetAddress", "")))

	openingHours = ""
	hours = get(data, "openHours", Dict())
	for k in GOGOCARTO_DAYS_ORDER
		haskey(hours, k) && (openingHours *= GOGOCARTO_DAYS[k]*" : "*string(hours[k])*"; ")
	end
	openingHours = openingHours == "" ? missing : openingHours

	description = gogocarto_str(get(data, "description", nothing))
	text = ismissing(description) ? name : description
	email = gogocarto_str(get(data, "email", nothing))
	site = gogocarto_str(get(data, "text_1731593643321", nothing))
	websites = Union{Missing, String}[]
	ismissing(site) || push!(websites, site)
	phone = gogocarto_str(get(data, "text_1731593645198", nothing))
	phoneNumber = ismissing(phone) ? missing : (p = OpenProduct.getPhoneNumber(phone); p == "" ? missing : p)

	created = get(data, "createdAt", nothing)
	startdate = created isa AbstractString && length(created) >= 10 ? created[1:10] : missing
	updated = get(data, "updatedAt", nothing)
	lastUpdateDate = updated isa AbstractString && length(updated) >= 19 ? DateTime(updated[1:19]) : now()
	images = get(data, "images", [])
	imageurl = isempty(images) ? missing : string(last(images))

	OpenProductProducer(
		Float64(lat), Float64(lon), 1.0, name, missing, missing, city, postCode,
		address, phoneNumber, missing, missing, email, websites,
		"Herboriste", text, "https://"*gogoid*".gogocarto.fr", imageurl, openingHours, "AX",
		startdate, missing, lastUpdateDate, 0
	)
end

function crawl_gogocarto(args)
	gogoid = args["source"]
	body = http_get("https://"*gogoid*".gogocarto.fr/api/elements.json?categories=")
	isnothing(body) && error("Can not read the GoGoCarto API of ", gogoid)
	items = JSON.parse(body)["data"]
	import_producers("gogocarto:"*gogoid, items, item -> parse_gogocarto_element(gogoid, item), args)
end

args = importer_args("Import producers from a GoGoCarto instance."; extra = s -> begin
	@add_arg_table! s begin
		"--source"
			help = "GoGoCarto instance (https://<source>.gogocarto.fr)."
			default = "herboristes"
	end
end)
crawl_gogocarto(args)
