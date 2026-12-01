#!/usr/bin/env -S julia --startup=no

######### https://www.amap44.org : producers of the AMAP of Loire-Atlantique #############
# The producers are listed in the WordPress sitemap (like parse_cagette.jl) :
#   https://www.amap44.org/wp-sitemap-posts-producteur-1.xml
# Each page https://www.amap44.org/producteurs/<slug>/ has : title, tags, description,
# "Informations pratiques" (address, e-mail, phone, web site, certifications) and, for most
# producers, a "Localisation" panel with latitude / longitude.
# TODO : opening hours

import HTTP, Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

const AMAP44_URL = "https://www.amap44.org"
const AMAP44_SITEMAP = AMAP44_URL * "/wp-sitemap-posts-producteur-1.xml"
const AMAP44_TAG_AB = 2 # Tag bit "AB", see OpenProduct.jl/src/tag.jl

# URLs of the producer pages found in the sitemap.
function amap44_urls()::Vector{String}
	xml = http_get(AMAP44_SITEMAP)
	isnothing(xml) && importer_fail("Can not read " * AMAP44_SITEMAP)
	urls = [String(m.captures[1]) for m in eachmatch(r"<loc>\s*([^<\s]+)\s*</loc>", xml)]
	isempty(urls) && importer_fail("No producer in " * AMAP44_SITEMAP)
	unique(urls)
end

nonempty(x) = (ismissing(x) || strip(x) == "") ? missing : String(strip(x))

# Text of the <dd> following the <dt> with this label in "Informations pratiques".
function amap44_info(root, label::AbstractString)::Union{Missing, Gumbo.HTMLElement}
	for item in eachmatch(sel"dl.amap44-info-list > div", root)
		dt = eachmatch(sel"dt", item)
		!isempty(dt) && strip(Gumbo.text(dt[1])) == label || continue
		dd = eachmatch(sel"dd", item)
		return isempty(dd) ? missing : dd[1]
	end
	missing
end
amap44_info_text(root, label) = (dd = amap44_info(root, label); ismissing(dd) ? missing : nonempty(Gumbo.text(dd)))

function parse_amap44_producer(url::AbstractString)
	body = http_get(url)
	isnothing(body) && error("can not read " * url)
	root = Gumbo.parsehtml(body).root

	titles = eachmatch(sel"header.amap44-hero h1", root)
	isempty(titles) && error("not a producer page")
	name = nonempty(Gumbo.text(titles[1]))
	ismissing(name) && error("no name")
	tags = [strip(Gumbo.text(a)) for a in eachmatch(sel"ul.amap44-tags a", root)]
	image = eachmatch(sel"div.amap44-hero__image img", root)
	imageurl = isempty(image) ? missing : nonempty(Gumbo.getattr(image[1], "src", ""))

	paragraphs = [strip(Gumbo.text(p)) for p in eachmatch(sel"div.amap44-content > p", root)]
	description = nonempty(join(filter(!isempty, replace.(paragraphs, ' ' => ' ')), "\n\n"))

	address = amap44_info_text(root, "Adresse")
	email = amap44_info_text(root, "Email")
	phone = amap44_info_text(root, "Téléphone")
	phoneNumber = ismissing(phone) ? missing : nonempty(OpenProduct.getPhoneNumber(phone))
	websites = Union{Missing, String}[]
	dd = amap44_info(root, "Site web")
	if !ismissing(dd)
		for a in eachmatch(sel"a", dd)
			href = Gumbo.getattr(a, "href", "")
			startswith(href, "http") && push!(websites, href)
		end
	end
	push!(websites, url)
	websites = unique(websites)[1:min(end, 3)]
	certifications = amap44_info_text(root, "Certification(s)")
	tag = (!ismissing(certifications) && occursin("AB", certifications)) ? AMAP44_TAG_AB : 0

	# Position : from the page, else geocoded from the address.
	lat = lon = 0.0
	score = 1.0
	m = match(r"Latitude\s*:\s*(-?[0-9.]+)\s*[^0-9-]*\s*Longitude\s*:\s*(-?[0-9.]+)", Gumbo.text(root))
	if !isnothing(m)
		lat, lon = parse(Float64, m.captures[1]), parse(Float64, m.captures[2])
		_, _, score, postCode, city, addr = OpenProduct.getAddressFromXY(lat, lon)
		postCode = postcode_int32(postCode)
	else
		ismissing(address) && error("no position and no address")
		lat, lon, score, postCode, city, addr = OpenProduct.getXYFromAddress2(address)
		postCode = postcode_int32(postCode)
	end
	(lat == 0 || lon == 0 || city == "" || ismissing(postCode)) && error("can not locate " * url)

	OpenProductProducer(
		lat, lon, score, name, missing, missing, city, postCode,
		ismissing(address) ? string(addr) : address, phoneNumber, missing, missing, email, websites,
		isempty(tags) ? missing : join(tags, "; "), ismissing(description) ? name : description, url, imageurl, missing, "A", # Only food products here
		missing, missing, now(), tag
	)
end

args = importer_args("Import the producers of AMAP 44 (amap44.org).")
import_producers("amap44", amap44_urls(), parse_amap44_producer, args; forceInsert=true)
