#!/bin/env julia
######### https://www.marques-de-france.fr #############
# The list of the "atelier" pages is built by parse_marquesdefrance.py (selenium) :
#   ./parse_marquesdefrance.py > parse_marquesdefrance.lst
# This script reads that list (one URL per line, file next to this script).

import HTTP, Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

const MARQUES_LIST = joinpath(@__DIR__, "parse_marquesdefrance.lst")

function get_text_from_xpath(xpath::Selector, text::Gumbo.HTMLElement)
	elem = get_from_xpath(xpath, text)
	if ismissing(elem)
		elem = get_from_xpath(sel"div.alert", text)
		if !ismissing(elem)
			println("WARNING : ", Gumbo.text(elem))
		end
		missing
	else
		Gumbo.text(elem)
	end
end
function get_from_xpath(xpath::Selector, text::Gumbo.HTMLElement)
	for value in eachmatch(xpath, text)
		return value
	end
	missing
end
function parse_marquesdefrance_marque(url::String)::Dict{Symbol, Union{String,Missing}}
	body = http_get(url)
	isnothing(body) && return Dict{Symbol, Union{String,Missing}}(:website => missing, :description => missing)
	html = Gumbo.parsehtml(body)
	elem = get_from_xpath(sel"a[title='Voir le site officiel']", html.root)
	# elem = get_from_xpath(sel".py-3 > div:nth-child(2) > div:nth-child(1) > a:nth-child(1)", html.root)
	website = missing
	if !ismissing(elem)
		website = Gumbo.getattr(elem, "href")
	end
	elem = get_from_xpath(sel"p.fs-4", html.root)
	description = missing
	if !ismissing(elem)
		description = Gumbo.text(elem)
	end
	Dict{Symbol, Union{String,Missing}}(
		:website => website,
		:description => description
	)
end
function parse_marquesdefrance_atelier(url)::Union{OpenProductProducer, Missing}
	body = http_get(url)
	isnothing(body) && (println("SKIP (can not read) : ", url); return missing)
	html = Gumbo.parsehtml(body)
	name = get_text_from_xpath(sel".sticky-top > div:nth-child(1) > div:nth-child(1) > h1:nth-child(1)", html.root)
	ismissing(name) && (println("SKIP (no name) : ", url); return missing)
	text = get_text_from_xpath(sel".sticky-top > div:nth-child(1) > div:nth-child(1) > p:nth-child(2)", html.root)
	website = Union{Missing, String}[]
	email = phoneNumber = phoneNumber2 = missing
	firstname = lastname = sourcekey = imageurl = missing
	addressQuery = get_text_from_xpath(sel"a[href='#map-canvas']", html.root)
	lat = lon = score = postCode = city = address = missing
	categories = "I"
	for value in eachmatch(sel"div.col-12 > a", html.root)
		link = Gumbo.getattr(value, "href")
		txt = Gumbo.text(value)
		if link == "#map-canvas"
			addressQuery = txt
		elseif startswith(link, "http:") || startswith(link, "https:")
			# not the map route nor the pages of marques-de-france itself
			occursin(r"google\.[a-z]+/maps|marques-de-france\.fr", link) || push!(website, link)
		elseif startswith(link, "tel:")
			number = OpenProduct.getPhoneNumber(link[5:end])
			if ismissing(phoneNumber)
				phoneNumber = number
			elseif ismissing(phoneNumber2)
				phoneNumber2 = number
			end
		end
	end
	if !ismissing(addressQuery)
		lat_, lon_, score_, postCode_, city_, address_ = OpenProduct.getXYFromAddress2(addressQuery)
		if lat_ != 0
			lat, lon, score, postCode, city, address = lat_, lon_, score_, Int32(postCode_), city_, address_
		end
	end
	shortDescription = ""
	sep = "Producteur pour les marques : '"
	for value in eachmatch(sel"a.listing-card", html.root)
		shortDescription *= sep*Gumbo.getattr(value, "title")
		sep = "', '"
		marque = parse_marquesdefrance_marque(Gumbo.getattr(value, "href"))
		website_0 = marque[:website]
		ismissing(website_0) || push!(website, website_0)
		description = marque[:description]
		ismissing(text) && !ismissing(description) && (text = description)
	end
	shortDescription != "" && (shortDescription *= "'")
	if ismissing(text)
		text = shortDescription
		println("Warning : no shop for '", name, "' (", url, ") ?")
	end
	OpenProductProducer(
		lat, lon, 1.0, strip(name), firstname, lastname, city, postCode,
		address, phoneNumber, phoneNumber2, missing, email, website,
		shortDescription, text, sourcekey, imageurl, missing, categories,
		"1900-01-01", missing, now(), 1 # tag 1 = PME
	)
end

# URLs of the ateliers, from the list built by parse_marquesdefrance.py.
function marquesdefrance_list()::Vector{String}
	if !isfile(MARQUES_LIST)
		println(stderr, "SOURCE LIST MISSING : ", MARQUES_LIST, " does not exist. Build it first with parse_marquesdefrance.py (needs selenium + Chrome) : ./parse_marquesdefrance.py > parse_marquesdefrance.lst")
		exit(1)
	end
	filter(l -> startswith(l, "http"), strip.(readlines(MARQUES_LIST)))
end

args = importer_args("Import the ateliers of https://www.marques-de-france.fr from parse_marquesdefrance.lst")
import_producers("marques-de-france", marquesdefrance_list(), parse_marquesdefrance_atelier, args)
