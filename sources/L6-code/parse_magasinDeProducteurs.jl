#!/usr/local/bin/julia
######### https://www.magasin-de-producteurs.fr #############
# The list page gives every shop, one page per shop with description, products (pictos),
# address, phone and web site.
# TODO : Get label, sell products

import HTTP, Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

const MAGASIN_URL = "https://www.magasin-de-producteurs.fr"

# Returns the OpenProductProducer of a shop page, or missing if the page is too poor.
function parse_producer(item)::Union{OpenProductProducer, Missing}
	name, url_prod = item
	body = http_get(url_prod)
	isnothing(body) && return missing
	html = Gumbo.parsehtml(body)
	description = ""
	shortDescription = ""
	address = phoneNumber = website = openingHours = missing
	city = missing
	postCode = missing
	x = y = score = missing
	ok = 0
	for p in eachmatch(sel"div#presentation p", html.root)
		val = Gumbo.text(p)
		if val != "" && val != "Ce magasin n'a pas encore mis à jour toutes ses informations.  Merci de votre indulgence"
			class = try
				Gumbo.getattr(p, "class")
			catch
				"NO_CLASS"
			end
			if class == "a_justify"
				ok += 1
				description *= val*". "
			elseif class == "NO_CLASS"
				ok += 1
				description *= "Spécialités : "*val
			end
		end
	end
	for p in eachmatch(sel"img.picto", html.root)
		if shortDescription == ""
			shortDescription = "Produits : "
			ok += 1
		else
			shortDescription *= ", "
		end
		shortDescription *= Gumbo.getattr(p, "title")
	end
	i = 0
	for p in eachmatch(sel"div#infos_utiles div.contact p", html.root)
		i += 1
		val = Gumbo.text(p)
		val == "" && continue
		if i == 1
			lat, lon, sc, pc, ct, ad = OpenProduct.getXYFromAddress2(val)
			if lat != 0
				x, y, score, postCode, city, address = lat, lon, sc, Int32(pc), ct, ad
				ok += 2
			end
		elseif i == 2
			phoneNumber = OpenProduct.getPhoneNumber(val)
			ok += 1
		elseif i == 3 && val != "-"
			website = val
			ok += 1
		end
	end
	for p in eachmatch(sel"div#infos_utiles div.horaires p", html.root)
		txt = strip(Gumbo.text(p))
		# Unknown content is reported but never stops the run (OPS-FND-020)
		txt != "HORAIRES" && txt != "" && println("Found horaire : ", txt)
	end
	(ok > 2 && !ismissing(x)) || (println("SKIP (OK=", ok, ") : ", url_prod); return missing)
	OpenProductProducer(
		x, y, score, name, missing, missing, city, postCode,
		address, phoneNumber, missing, missing, missing, Union{Missing, String}[website],
		shortDescription == "" ? missing : shortDescription, description == "" ? missing : description,
		MAGASIN_URL, missing, openingHours, "AG", # Only food product from that website
		missing, missing, now(), 0
	)
end

# (name, url) of every shop of the list page.
function magasin_list()
	body = http_get(MAGASIN_URL*"/liste-des-magasins-de-producteurs.php")
	isnothing(body) && error("Can not read the list of shops of "*MAGASIN_URL)
	html = Gumbo.parsehtml(body)
	items = Tuple{String, String}[]
	for a in eachmatch(sel"ul#list_allmags li div.info_shop a", html.root)
		push!(items, (String(strip(Gumbo.text(a))), MAGASIN_URL*"/"*Gumbo.getattr(a, "href")))
	end
	items
end

args = importer_args("Import the shops of https://www.magasin-de-producteurs.fr")
import_producers("magasin-de-producteurs", magasin_list(), parse_producer, args)
