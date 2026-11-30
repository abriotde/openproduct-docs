#!/usr/local/bin/julia
######### https://www.mon-producteur.com #############
# TODO : Get label, sell products

import HTTP, Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

departements = Dict(
        1=>"ain",
        2=>"aisne",
        3=>"allier",
        4=>"alpes-de-haute-provence",
        5=>"hautes-alpes",
        6=>"alpes-maritimes",
        7=>"ardeche",
        8=>"ardennes",
        9=>"ariege",
        10=>"aube",
        11=>"aude",
        12=>"aveyron",
        13=>"bouches-du-rhone",
        14=>"calvados",
        15=>"cantal",
        16=>"charente",
        17=>"charente-maritime",
        18=>"cher",
        19=>"correze",
        20=>"corse",
        21=>"cote-d-or",
        22=>"cotes-d-armor",
        23=>"creuse",
        24=>"dordogne",
        25=>"doubs",
        26=>"drome",
        27=>"eure",
        28=>"eure-et-loir",
        29=>"finistere",
        30=>"gard",
        31=>"haute-garonne",
        32=>"gers",
        33=>"gironde",
        34=>"herault",
        35=>"ille-et-vilaine",
        36=>"indre",
        37=>"indre-et-loire",
        38=>"isere",
        39=>"jura",
        40=>"landes",
        41=>"loir-et-cher",
        42=>"loire",
        43=>"haute-loire",
        44=>"loire-atlantique",
        45=>"loiret",
        46=>"lot",
        47=>"lot-et-garonne",
        48=>"lozere",
        49=>"maine-et-loire",
        50=>"manche",
        51=>"marne",
        52=>"haute-marne",
        53=>"mayenne",
        54=>"meurthe-et-moselle",
        55=>"meuse",
        56=>"morbihan",
        57=>"moselle",
        58=>"nievre",
        59=>"nord",
        60=>"oise",
        61=>"orne",
        62=>"pas-de-calais",
        63=>"puy-de-dome",
        64=>"pyrenees-atlantiques",
        65=>"hautes-pyrenees",
        66=>"pyrenees-orientales",
        67=>"bas-rhin",
        68=>"haut-rhin",
        69=>"rhone",
        70=>"haute-saone",
        71=>"saone-et-loire",
        72=>"sarthe",
        73=>"savoie",
        74=>"haute-savoie",
        75=>"paris",
        76=>"seine-maritime",
        77=>"seine-et-marne",
        78=>"yvelines",
        79=>"deux-sevres",
        80=>"somme",
        81=>"tarn",
        82=>"tarn-et-garonne",
        83=>"var",
        84=>"vaucluse",
        85=>"vendee",
        86=>"vienne",
        87=>"haute-vienne",
        88=>"vosges",
        89=>"yonne",
        90=>"territoire-de-belfort",
        91=>"essonne",
        92=>"hauts-de-seine",
        93=>"seine-saint-denis",
        94=>"val-de-marne",
        95=>"val-d-oise"
)

# Returns the OpenProductProducer of a producer page, or missing if the page is too poor.
# item = (url, name, shortDescription) as found in the list of a departement.
function parse_producer(item)::Union{OpenProductProducer, Missing}
	url_prod, name, shortDescription = item
	body = http_get(url_prod)
	isnothing(body) && return missing
	html = Gumbo.parsehtml(body)
	description = ""
	lastname = missing
	address = phoneNumber = city = postCode = lat = lon = score = missing
	ok = 0
	i = 0
	for div in eachmatch(sel"div#product_coords p", html.root)
		vals = split.(string(div), "<br/>")
		for val in vals
			val = strip(replace(val, r"</?p>"=>""))
			if val != ""
				if i == 0
					lastname = String(val)
					ok += 1
				elseif i == 1
					x, y, sc, pc, ct, ad = OpenProduct.getXYFromAddress2(val)
					if x != 0
						lat, lon, score, postCode, city, address = x, y, sc, Int32(pc), ct, ad
						ok += 2
					end
				elseif i == 3
					phoneNumber = OpenProduct.getPhoneNumber(val)
					ok += 1
				end
			end
			i += 1
		end
	end
	for div in eachmatch(sel"div.titre-prod h2", html.root)
		name = strip(Gumbo.text(div))
	end
	for div in eachmatch(sel"div.titre-prod h3", html.root)
		shortDescription = strip(Gumbo.text(div))
	end
	sep = "Produits proposés : "
	for div in eachmatch(sel"td.precisions", html.root)
		description *= sep*strip(Gumbo.text(div))
		sep = "; "
	end
	(ok > 2 && !ismissing(lat)) || (println("SKIP (OK=", ok, ") : ", url_prod); return missing)
	OpenProductProducer(
		lat, lon, score, String(name), missing, lastname, city, postCode,
		address, phoneNumber, missing, missing, missing, Union{Missing, String}[],
		shortDescription == "" ? missing : String(shortDescription), description == "" ? missing : description,
		"https://www.mon-producteur.com", missing, missing, "A", # Only food product from that website
		missing, missing, now(), 0
	)
end

# (url, name, shortDescription) of the producers of a departement (all pages).
function parse_departement(deptnum::Int; pageNum::Int=0)
	items = Tuple{String, String, String}[]
	deptname = departements[deptnum]
	deptnumStr = lpad(string(deptnum), 2, "0")
	url = "https://www.mon-producteur.com/recherche/"*deptnumStr*"-"*deptname
	pageNum > 0 && (url = url*"?p="*string(pageNum))
	body = http_get(url)
	if isnothing(body)
		println("WARNING : can not read ", url)
		if pageNum == 0 # the first page is missing: site down / in maintenance / changed
			println(stderr, "SOURCE UNAVAILABLE : ", url, " is not readable (site in maintenance or URL changed).")
			exit(1)
		end
		return items
	end
	html = Gumbo.parsehtml(body)
	if pageNum == 0 # We get the first page by default, get the others
		for pagination in eachmatch(sel"div#pagination ul.pagination li a", html.root)
			paginationVal = Gumbo.text(pagination)
			if !isempty(paginationVal) && paginationVal[1] >= '0' && paginationVal[1] <= '9'
				append!(items, parse_departement(deptnum, pageNum=parse(Int, paginationVal)))
			end
		end
	end
	for producerDiv in eachmatch(sel"ul#product_list li h3", html.root)
		url_prod = ""
		producerName = ""
		shortDescription = ""
		for child in Gumbo.children(producerDiv)
			if child isa Gumbo.HTMLText
				shortDescription = String(strip(Gumbo.text(child)))
			elseif child isa Gumbo.HTMLElement{:a}
				url_prod = Gumbo.getattr(child, "href")
				producerName = Gumbo.getattr(child, "title")
			end
		end
		url_prod == "" || push!(items, (url_prod, producerName, shortDescription))
	end
	items
end

args = importer_args("Import the producers of https://www.mon-producteur.com"; extra = s -> begin
	@add_arg_table! s begin
		"--dept"
			help = "Import a uniq departement."
			arg_type = Int
		"--all", "-a"
			help = "Import all departements (default none)."
			action = :store_true
	end
end)
items = Tuple{String, String, String}[]
if !isnothing(args["dept"])
	haskey(departements, args["dept"]) || error("Unknown departement : ", args["dept"])
	append!(items, parse_departement(args["dept"]))
elseif args["all"]
	for num in sort(collect(keys(departements)))
		append!(items, parse_departement(num))
	end
else
	println("Nothing to do : use --dept <number> or --all.")
end
import_producers("mon-producteur", unique(items), parse_producer, args)
