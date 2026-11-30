#!/usr/local/bin/julia
using ArgParse

######### https://ouacheterlocal.fr/les-producteurs/ ##############
# WordPress site (not GoGoCarto). The sitemaps producteur-sitemapN.xml list the pages
# https://ouacheterlocal.fr/les-producteurs/<slug>/ ; each page gives the name (h1),
# the description (first div.editor), TEL / Email / Site / Adresse and the update date.
# The address has no GPS position : it is located with the address API (getXYFromAddress2).

import HTTP, Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

const OACL_URL = "https://ouacheterlocal.fr"

# Text of a node (spaces normalized), or missing if empty.
function oacl_text(node)::Union{String, Missing}
	text = strip(replace(Gumbo.text(node), r"\s+" => " "))
	text == "" ? missing : String(text)
end

# URLs of the producers pages, from the sitemaps producteur-sitemapN.xml.
function oacl_sitemap()::Vector{String}
	index = http_get(OACL_URL*"/sitemap_index.xml"; headers=["User-Agent" => "Mozilla/5.0"])
	isnothing(index) && error("Can not read "*OACL_URL*"/sitemap_index.xml")
	urls = String[]
	for m in eachmatch(r"<loc>\s*([^<\s]*/producteur-sitemap[0-9]*\.xml)\s*</loc>", index)
		xml = http_get(m.captures[1]; headers=["User-Agent" => "Mozilla/5.0"])
		isnothing(xml) && (println("WARNING : can not read ", m.captures[1]); continue)
		for u in eachmatch(r"<loc>\s*([^<\s]*/les-producteurs/[^<\s/]+/?)\s*</loc>", xml)
			push!(urls, u.captures[1])
		end
	end
	unique(urls)
end

# Returns the OpenProductProducer of a page, or missing if it can not be located.
function parse_ouacheterlocal_producer(url::String)::Union{OpenProductProducer, Missing}
	body = http_get(url; headers=["User-Agent" => "Mozilla/5.0"])
	isnothing(body) && error("Can not read "*url)
	doc = Gumbo.parsehtml(body).root
	h1 = eachmatch(sel"h1", doc)
	isempty(h1) && return missing
	name = oacl_text(h1[1])
	ismissing(name) && return missing

	description = missing
	editors = eachmatch(sel"div.editor", doc)
	isempty(editors) || (description = oacl_text(editors[1]))
	text = ismissing(description) ? name : description

	phoneNumber = email = site = addressText = missing
	for m in eachmatch(r"TEL\.?:\s*</span>\s*([^<]*)<"i, body)
		phoneNumber = OpenProduct.getPhoneNumber(String(m.captures[1]))
		phoneNumber == "" && (phoneNumber = missing)
		break
	end
	for m in eachmatch(r"href=\"mailto:([^\"\s]+)\""i, body)
		occursin(r"^[^@\s]+@[^@\s]+$", m.captures[1]) && (email = String(m.captures[1]))
		break
	end
	for m in eachmatch(r"Site\s*:\s*</span>\s*<a href=\"(https?://[^\"\s]+)\""i, body)
		site = String(m.captures[1])
		break
	end
	for m in eachmatch(r"Adresse\s*:</span>\s*<span[^>]*>([^<]*)<"i, body)
		a = strip(replace(String(m.captures[1]), r"\s+" => " "))
		a == "" || (addressText = String(a))
		break
	end
	ismissing(addressText) && return missing
	lat, lon, score, postCode, city, address = OpenProduct.getXYFromAddress2(addressText)
	(lat == 0 || postCode == 0) && return missing

	websites = Union{Missing, String}[]
	ismissing(site) || push!(websites, site)
	push!(websites, url)
	lastUpdateDate = now()
	m = match(r"Mise à jour le\s*:\s*([0-9]{2})/([0-9]{2})/([0-9]{4})", body)
	isnothing(m) || (lastUpdateDate = DateTime(parse(Int, m[3]), parse(Int, m[2]), parse(Int, m[1])))
	m = match(r"property=\"og:image\" content=\"([^\"]+)\"", body)
	imageurl = isnothing(m) ? missing : String(m[1])

	OpenProductProducer(
		Float64(lat), Float64(lon), Float64(score), name, missing, missing, string(city), Int32(postCode),
		string(address), phoneNumber, missing, missing, email, websites,
		"Producteur", text, OACL_URL, imageurl, missing, "AX",
		missing, missing, lastUpdateDate, 0
	)
end

args = importer_args("Import producers from ouacheterlocal.fr.")
urls = oacl_sitemap()
println("Sitemap : ", length(urls), " producers.")
import_producers("ouacheterlocal", urls, parse_ouacheterlocal_producer, args)
