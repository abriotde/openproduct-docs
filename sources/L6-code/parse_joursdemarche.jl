#!/usr/local/bin/julia
using ArgParse

######### https://www.jours-de-marche.fr/producteur-local #############
# The page of a departement lists the producers (div#producteurNNN, link in h3 a);
# the page of a producer gives the description, phone, e-mail, website and postal address
# (located with the address API, getXYFromAddress2).
# TODO : Get label, sell products

import HTTP, Gumbo
using Cascadia, Dates

include("connect.jl")
include("common.jl")

const JDM_URL = "https://www.jours-de-marche.fr"
const JDM_HEADERS = ["User-Agent" => "Mozilla/5.0"]

const JDM_DEPARTEMENTS = Dict(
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

const JDM_REGEX_ID = r"^producteur([0-9]+)$"

# Text of a node (spaces normalized), or "".
jdm_text(node) = String(strip(replace(Gumbo.text(node), r"\s+" => " ")))

# (url, name) of the producers listed on the page of a departement.
function jdm_list_departement(deptnum::Int)::Vector{Tuple{String, String}}
	deptname = JDM_DEPARTEMENTS[deptnum]
	deptnumStr = lpad(string(deptnum), 2, "0")
	body = http_get(JDM_URL*"/producteur-local/"*deptnumStr*"-"*deptname*"/"; headers=JDM_HEADERS)
	isnothing(body) && error("Can not read the page of departement ", deptnum)
	items = Tuple{String, String}[]
	for div in eachmatch(sel"div.col-12", Gumbo.parsehtml(body).root)
		id = get(div.attributes, "id", "")
		occursin(JDM_REGEX_ID, id) || continue
		for link in eachmatch(sel"h3 a", div)
			push!(items, (Gumbo.getattr(link, "href"), jdm_text(link)))
		end
	end
	items
end

# Returns the OpenProductProducer of a producer page, or missing if it has not enough information.
function parse_joursdemarche_producer(item::Tuple{String, String})::Union{OpenProductProducer, Missing}
	url, listName = item
	body = http_get(url; headers=JDM_HEADERS)
	isnothing(body) && error("Can not read "*url)
	doc = Gumbo.parsehtml(body).root
	h1 = eachmatch(sel"h1", doc)
	name = isempty(h1) ? listName : jdm_text(h1[1])
	name == "" && (name = listName)
	name == "" && return missing

	description = ""
	addressLines = String[]
	phoneNumber = email = missing
	websites = Union{Missing, String}[]
	markets = String[]
	for block in eachmatch(sel"div.rounded", doc)
		title = eachmatch(sel"h2", block)
		title = isempty(title) ? "" : jdm_text(title[1])
		if title == "" && !isempty(eachmatch(sel"h1", block))
			# Identity block : phone button and description
			for a in eachmatch(sel"a[href^=tel]", block)
				phoneNumber = ismissing(phoneNumber) ? Gumbo.getattr(a, "href") : phoneNumber
			end
			for p in eachmatch(sel"p", block)
				attrs = p isa Gumbo.HTMLElement ? p.attributes : Dict()
				haskey(attrs, "class") && continue
				description = jdm_text(p)
			end
		elseif startswith(title, "Coordonn")
			for p in eachmatch(sel"p", block)
				# Postal address : lines separated by <br>, the first lines are the header and the name
				lines = [replace(strip(replace(Gumbo.text(n), r"\s+" => " ")), r"^\s+" => "") for n in p.children if n isa Gumbo.HTMLText]
				lines = filter(!isempty, lines)
				length(lines) >= 2 && (addressLines = lines[2:end])
			end
			for a in eachmatch(sel"a", block)
				href = get(a.attributes, "href", "")
				if startswith(href, "tel:")
					ismissing(phoneNumber) && (phoneNumber = href)
				elseif startswith(href, "mailto:")
					email = href[8:end]
				elseif occursin(r"^https?://"i, href)
					push!(websites, href)
				end
			end
		elseif startswith(title, "Lieux de vente")
			for li in eachmatch(sel"li", block)
				t = jdm_text(li)
				# an item whose market name is empty ("<a></a> le vendredi") is useless
				any(a -> jdm_text(a) != "", eachmatch(sel"a", li)) && push!(markets, t)
			end
		end
	end
	isempty(addressLines) && return missing
	if !ismissing(phoneNumber)
		phoneNumber = OpenProduct.getPhoneNumber(replace(String(phoneNumber), r"^tel:"i => ""))
		phoneNumber == "" && (phoneNumber = missing)
	end
	(!ismissing(email) && !occursin(r"^[^@\s]+@[^@\s]+$", email)) && (email = missing)
	unique!(websites)
	push!(websites, url)

	addressText = join(addressLines, " ")
	lat, lon, score, postCode, city, address = OpenProduct.getXYFromAddress2(addressText)
	(lat == 0 || postCode == 0) && return missing

	OpenProductProducer(
		Float64(lat), Float64(lon), Float64(score), name, missing, missing, string(city), Int32(postCode),
		string(address), phoneNumber, missing, missing, email, websites,
		missing, description == "" ? name : description, JDM_URL, missing,
		isempty(markets) ? missing : join(markets, "; "), "A", # Only food product from that website
		missing, missing, now(), 0
	)
end

args = importer_args("Import producers from jours-de-marche.fr."; extra = s -> begin
	@add_arg_table! s begin
		"--dept"
			help = "Import a uniq departement (number)."
			arg_type = Int
		"--all", "-a"
			help = "Import all departements."
			action = :store_true
	end
end)

deptnums = if !isnothing(args["dept"])
	haskey(JDM_DEPARTEMENTS, args["dept"]) || (println("ERROR : unknown departement ", args["dept"]); exit(1))
	[args["dept"]]
elseif args["all"]
	sort(collect(keys(JDM_DEPARTEMENTS)))
else
	println("ERROR : give --dept <number> or --all."); exit(1)
end
items = Tuple{String, String}[]
for deptnum in deptnums
	try
		append!(items, jdm_list_departement(deptnum))
	catch err
		println("ERROR : fail listing departement ", deptnum, " : ", err)
	end
	length(deptnums) > 1 && sleep(args["delay"])
end
println(length(items), " producers listed.")
import_producers("jours-de-marche", items, parse_joursdemarche_producer, args)
