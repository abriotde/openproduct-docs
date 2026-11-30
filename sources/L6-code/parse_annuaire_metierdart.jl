#!/usr/local/bin/julia

######### Annuaire des métiers d'art, Institut National des Métiers d'Art (INMA) #############
# https://www.institut-savoirfaire.fr/annuaire  (formerly annuaire.institut-savoirfaire.fr)
#  - the listing  /annuaire?region=<n>&page=<p>  gives 12 actors per page (links /acteur/<slug>);
#    the pager does not stop : after the last page it returns the last page again, so the
#    crawl stops when a page brings no new actor.
#  - each actor page gives name, address, phone, website, "Domaines / Métier d'art", description.
# Regions : 1 Auvergne-Rhône-Alpes, 2 Bourgogne-Franche-Comté, 3 Bretagne, 4 Centre-Val de Loire,
#           5 Corse, 6 Grand Est, 7 Hauts-de-France, 8 Île-de-France, 9 Normandie, 10 Nouvelle-Aquitaine,
#           11 Occitanie, 12 Pays de la Loire, 13 PACA, 14.. overseas.

import Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

const ANNUAIRE_URL = "https://www.institut-savoirfaire.fr"

categoriesByUnivers = Dict(
	"Equipement de la maison et agencement intérieur" => "O",
	"Jeux et jouets" => "OU",
	"Ameublement et Décoration" => "O0",
	"Orfèvrerie" => "O0",
	"Luminaires" => "O0",
	"Objets décoratifs" => "O0",
	"Saveurs sucrées" => "AX",
	"Vannier" => "O0",
	"Maître verrier (Vitrailliste)" => "OV",
	"Brodeur" => "HT",
	"Couverture" => "",
	"Toiture" => "",
	"Charpente" => "",
	"Sculpture et travail de la pierre" => "OZ",
	"Equipements et accessoires de cuisine" => "OF",
	"Ferronnerie" => "OF",
	"Orfèvre" => "OF",
	"Tailleur de pierre" => "OZ",
	"Céramiste" => "OQ",
	"Mobilier" => "O0",
	"Haute-couture et prêt-à-porter" => "HT",
	"Lunetier" => "H1",
	"Menuisier" => "O0",
	"Sellier-maroquinier" => "H2",
	"Luthier en guitare et/ou Restaurateur de guitares" => "O0",
	"Peintre sur mobilier" => "O0",
	"Ebéniste" => "O0",
	"Musique" => "O5",
	"Imprimeur" => "OS",
	"Bijoutier fantaisie" => "OB",
	"Fabricant de serrures" => "OF",
	"Cartonnier" => "O",
	"Coutelier" => "OR",
	"Feutrier" => "HT",
	"Tisserand" => "HT",
	"Boissons et spiritueux" => "AF",
	"Architecture et Patrimoine Bâti" => "OU",
)
categoriesByUniversLower = Dict(lowercase(k) => v for (k, v) in categoriesByUnivers)

# URLs of the actors (at most `limit` if limit > 0), for one region (0 = all regions).
function annuaire_list(area::Int, limit::Int)::Vector{String}
	regions = area > 0 ? [area] : collect(1:23)
	urls = String[]
	for region in regions
		seen = Set{String}()
		for page in 0:10000
			body = http_get(ANNUAIRE_URL * "/annuaire?region=" * string(region) * "&page=" * string(page))
			isnothing(body) && (println("WARNING : can not read region ", region, " page ", page); break)
			links = [ANNUAIRE_URL * m.captures[1] for m in eachmatch(r"href=\"(/acteur/[^\"#?]+)\"", body)]
			fresh = [u for u in unique(links) if !(u in seen)]
			isempty(fresh) && break
			union!(seen, fresh)
			append!(urls, fresh)
			limit > 0 && length(urls) >= limit && return urls[1:limit]
		end
		println("Region ", region, " : ", length(seen), " actors.")
	end
	unique(urls)
end

# Returns the OpenProductProducer of an actor page, or missing if it can not be located.
function parse_annuaire_producer(url::String)
	body = http_get(url)
	isnothing(body) && error("Can not read " * url)
	html = Gumbo.parsehtml(body)
	name = ""
	for div in eachmatch(sel"h1.presentation-intro__title span", html.root)
		name = strip(Gumbo.text(div))
	end
	name == "" && return missing
	addressQuery = ""
	websites = Union{Missing, String}[]
	phoneNumber = email = missing
	for div in eachmatch(sel"div.contact-card__content", html.root)
		for sdiv in eachmatch(sel"address span.contact-card__address-line", div)
			isempty(eachmatch(sel"a", sdiv)) || continue # phone line
			addressQuery = join(strip.(split(Gumbo.text(sdiv), '\n')), ", ")
			addressQuery = replace(addressQuery, r"(,\s*)+" => ", ")
			addressQuery = strip(addressQuery, [',', ' '])
		end
	end
	# Contacts : phone, e-mail and websites are in the contact card and in the summary buttons.
	for a in eachmatch(sel"div.contact-card__content a, ul.presentation-summary-buttons a, div.presentation-summary ul.social-list a", html.root)
		href = strip(get(a.attributes, "href", ""))
		if startswith(href, "tel:")
			ismissing(phoneNumber) && (phoneNumber = replace(href[5:end], r"\D" => ""))
		elseif startswith(href, "mailto:")
			email = href[8:end]
		elseif startswith(href, "http")
			href in websites || push!(websites, href)
		end
	end
	addressQuery == "" && return missing
	lat, lon, score, postCode, city, address = OpenProduct.getXYFromAddress2(addressQuery)
	(ismissing(lat) || lat == 0) && return missing
	postCode = postCode isa AbstractString ? parse(Int32, postCode) : Int32(postCode)

	startdate = missing
	univers = shortDescription = sep = ""
	for dl in eachmatch(sel"dl.presentation-summary-details", html.root)
		values = [strip(replace(Gumbo.text(dd), r"\s+" => " ")) for dd in eachmatch(sel"dd", dl)]
		for (i, dt) in enumerate(eachmatch(sel"dt", dl))
			i > length(values) && break
			key = lowercase(strip(Gumbo.text(dt)))
			value = values[i]
			if key == "domaines / métier d'art"
				univers = value
			elseif key == "univers de marché"
				univers == "" && (univers = value)
				shortDescription *= sep * key * ": " * value
				sep = "; "
			elseif key == "année de création"
				occursin(r"^[0-9]{4}$", value) && (startdate = value * "-01-01")
			elseif key != "région"
				shortDescription *= sep * key * ": " * value
				sep = "; "
			end
		end
	end
	description = ""
	for div in eachmatch(sel"div.presentation-info-content p", html.root)
		description *= Gumbo.text(div)
	end
	category = ""
	for uni in split(univers, [';', ',', '-'])
		uni = strip(uni)
		(category == "" || category == "_") && (category = get(categoriesByUniversLower, lowercase(uni), "_"))
	end
	if category == "_"
		println("WARNING : Unknown univers '", univers, "' (", url, ")")
	end
	category in ("", "_") && (category = "O") # generic craft category

	OpenProductProducer(
		lat, lon, score, name, missing, missing,
		string(city), postCode, string(address), phoneNumber, missing,
		missing, email, websites,
		shortDescription == "" ? missing : shortDescription, description == "" ? missing : description,
		ANNUAIRE_URL, missing, missing, category,
		startdate, missing, now(), 0
	)
end

args = importer_args("Import the actors of the INMA directory (annuaire des métiers d'art).";
	extra = s -> @add_arg_table! s begin
		"--area"
			help = "Import a uniq region of the site (1..23, see the header of this script); default: all."
			arg_type = Int
			default = 0
	end)
urls = annuaire_list(args["area"], args["limit"])
println(length(urls), " actors listed.")
import_producers("annuaire_metierdart", urls, parse_annuaire_producer, args; forceInsert=true)
