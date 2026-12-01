#!/usr/bin/env julia
#=
	Check SIRET numbers of producers with the official free API
	https://recherche-entreprises.api.gouv.fr (no token needed, max 7 requests/second).

	For each producer :
	 - siret_status = 'ok' (establishment active) or 'ko' (closed / not found)
	 - company_infos = JSON returned by the API
	 - status = 'hs' when the company is closed (not when it is merely not found)
	 - address, post_code, city, latitude, longitude : filled ONLY when empty/invalid in DB
	   (nothing existing is overwritten)

	Default = dry run (nothing written). Add --apply to update the DB.

	Usage:
		julia checkProducersFromSiret.jl [--apply] [--limit 100] [--id 123] [--recheck] [--reinit]

	As a library (see checkProducers.jl): include this file, then call
		CheckProducersFromSiret.checkSirets(db, args)
	with an open connection and the options of parse_commandline (Dict). Nothing runs on include.
=#
# Bootstrap once per process: connect.jl defines OpenProduct, ROOT_PATH ... in Main.
isdefined(Main, :OpenProduct) || include("connect.jl")

module CheckProducersFromSiret
using ArgParse
import HTTP, JSON, DBInterface, LibPQ
import ..OpenProduct

const API_URL = "https://recherche-entreprises.api.gouv.fr/search"

function parse_commandline(argv=ARGS)
	s = ArgParseSettings()
	@add_arg_table! s begin
		"--apply"; help = "Write in DB (default: dry run)"; action = :store_true
		"--limit"; help = "Max number of producers"; arg_type = Int; default = 100
		"--id"; help = "Only this producer id"; arg_type = Int; default = 0
		"--recheck"; help = "Also re-check producers whose siret_status is already set"; action = :store_true
		"--reinit"; help = "Set siret_status to NULL for all producers with a siret, then exit (dry run unless --apply)"; action = :store_true
		"--out"; help = "CSV report"; default = "checkProducersFromSiret.csv"
	end
	parse_args(argv, s)
end

# "LE FOSSE RAFFRAY" => "Le Fosse Raffray"
const SMALL_WORDS = Set(["de", "du", "des", "la", "le", "les", "sur", "sous", "en", "et", "au", "aux", "l", "d"])
function prettify(s::AbstractString)
	words = split(lowercase(strip(s)), r"\s+")
	join([(i > 1 && w in SMALL_WORDS) ? w : titlecase(w) for (i, w) in enumerate(words)], " ")
end

#=
	@return (status, info)
		status : :ok, :closed, :notfound, :error, :invalid
		info   : Dict (API result) or nothing
=#
function getSiretInfos(siret::AbstractString)
	siret = filter(isdigit, siret)
	if length(siret) != 14 && length(siret) != 9
		return :invalid, nothing
	end
	for attempt in 1:3
		r = try
			HTTP.get(API_URL*"?q="*siret*"&page=1&per_page=1", request_timeout=30, connect_timeout=15, status_exception=false)
		catch err
			println("  ERROR HTTP : ", err); return :error, nothing
		end
		if r.status == 429  # rate limit
			sleep(2attempt); continue
		elseif r.status == 400 || r.status == 404
			return :notfound, nothing
		elseif r.status != 200
			println("  ERROR HTTP status ", r.status); return :error, nothing
		end
		results = JSON.parse(String(r.body))["results"]
		isempty(results) && return :notfound, nothing
		company = results[1]
		# Find the establishment (the one given by siret, else the headquarters)
		building = company["siege"]
		if length(siret) == 14
			for b in get(company, "matching_etablissements", [])
				if b["siret"] == siret; building = b; end
			end
			if get(building, "siret", "") != siret
				return :notfound, nothing   # siren found but not this establishment
			end
		end
		info = Dict{String,Any}("company" => company, "building" => building)
		closed = get(company, "etat_administratif", "A") != "A" || get(building, "etat_administratif", "A") != "A"
		return (closed ? :closed : :ok), info
	end
	:error, nothing
end

function buildAddress(b)
	street = join(filter(!isempty, [
		string(something(get(b, "numero_voie", nothing), "")),
		string(something(get(b, "indice_repetition", nothing), "")),
		string(something(get(b, "type_voie", nothing), "")),
		string(something(get(b, "libelle_voie", nothing), ""))]), " ")
	complement = string(something(get(b, "complement_adresse", nothing), ""))
	parts = filter(!isempty, [prettify(complement), prettify(street)])
	isempty(parts) && return ""   # no street (e.g. address not public) : useless
	join(parts, ", ")*", "*string(b["code_postal"])*" "*prettify(string(b["libelle_commune"]))
end

# args: Dict with the keys of parse_commandline ("apply", "limit", "id", "recheck", "reinit", "out").
# The connection is opened and closed by the caller.
function checkSirets(db, args)
	apply = args["apply"]
	println(apply ? "MODE: APPLY (DB will be updated)" : "MODE: DRY RUN (use --apply to update DB)")

	where_id = args["id"] > 0 ? "AND id = $(args["id"])" : ""
	if args["reinit"]
		where_siret = """siret_number IS NOT NULL AND siret_number NOT IN ('','0')
				AND status NOT IN ('hs','hors-sujet') $where_id"""
		if apply
			res = DBInterface.execute(db, "UPDATE producers SET siret_status = NULL WHERE "*where_siret)
			println(LibPQ.num_affected_rows(res), " producers: siret_status set to NULL.")
		else
			n = first(DBInterface.execute(db, "SELECT count(*) AS n FROM producers WHERE "*where_siret)).n
			println("Dry run: ", n, " producers would get siret_status = NULL.")
		end
		return
	end
	where_status = args["recheck"] ? "" : "AND (siret_status IS NULL OR siret_status = 'unknown')"
	sql = """SELECT id, company_name, siret_number, post_code,
				coalesce(address,'') AS address, coalesce(city,'') AS city,
				latitude, longitude
			FROM producers
			WHERE siret_number IS NOT NULL AND siret_number NOT IN ('','0')
				AND status NOT IN ('hs','hors-sujet')
				$where_status $where_id
			ORDER BY id LIMIT \$1"""
	rows = collect(DBInterface.execute(db, sql, [args["limit"]]))
	println(length(rows), " producers to process")

	report = open(args["out"], "w")
	println(report, "id;name;siret;siret_status;field;value")
	nbUpd = 0
	counts = Dict{Symbol,Int}()
	for row in rows
		sleep(0.2)   # API limit : 7 requests/second
		status, info = getSiretInfos(row.siret_number)
		counts[status] = get(counts, status, 0) + 1
		status == :error && continue   # transient problem : leave DB untouched
		siretStatus = status == :ok ? "ok" : "ko"
		name = replace(row.company_name, ";" => ",")
		println("#", row.id, " ", row.company_name, " (", row.siret_number, ") => ", status)
		println(report, row.id, ";", name, ";", row.siret_number, ";", siretStatus, ";;")

		sets = String[]; vals = Any[]
		function addField(field, val, guard)
			println("    ", field, " = ", val)
			println(report, row.id, ";", name, ";", row.siret_number, ";", siretStatus, ";", field, ";", replace(string(val), ";" => ","))
			push!(vals, val)
			# Only overwrite if still empty/invalid in DB
			push!(sets, field*" = CASE WHEN "*guard*" THEN \$"*string(length(vals))*" ELSE "*field*" END")
		end

		if !isnothing(info)
			b = info["building"]
			if row.address == "" && !isnothing(get(b, "code_postal", nothing))
				addr = buildAddress(b)
				addr != "" && addField("address", addr, "coalesce(address,'')=''")
			end
			if (ismissing(row.post_code) || row.post_code < 1000 || row.post_code > 100000) && !isnothing(get(b, "code_postal", nothing))
				addField("post_code", parse(Int, b["code_postal"]), "(coalesce(post_code,0)<1000 OR post_code>100000)")
			end
			if row.city == "" && !isnothing(get(b, "libelle_commune", nothing))
				addField("city", prettify(b["libelle_commune"]), "coalesce(city,'')=''")
			end
			lat = tryparse(Float64, string(something(get(b, "latitude", nothing), "")))
			lon = tryparse(Float64, string(something(get(b, "longitude", nothing), "")))
			if (ismissing(row.latitude) || row.latitude == 0 || ismissing(row.longitude) || row.longitude == 0) && !isnothing(lat) && !isnothing(lon)
				addField("latitude", lat, "coalesce(latitude,0)=0")
				addField("longitude", lon, "coalesce(longitude,0)=0")
			end
		end

		if status == :closed
			println("    status = hs (company closed)")
			println(report, row.id, ";", name, ";", row.siret_number, ";", siretStatus, ";status;hs")
		end

		if apply
			if status == :closed
				push!(sets, "status = 'hs'::public.enumproducerstatus")
			end
			# siret_status / company_infos are only set when siret_status is not yet decided
			infosJson = isnothing(info) ? "{}" : JSON.json(Dict(
				k => v for (k, v) in info["company"] if k != "complements" && k != "finances"))
			push!(vals, siretStatus); push!(sets, "siret_status = \$"*string(length(vals))*"::public.enumstatus")
			push!(vals, infosJson);   push!(sets, "company_infos = \$"*string(length(vals)))
			push!(vals, row.id)
			sqlUpd = "UPDATE producers SET "*join(sets, ", ")*" WHERE id = \$"*string(length(vals))
			DBInterface.execute(db, sqlUpd, vals)
			nbUpd += 1
		end
	end
	close(report)
	println("Results : ", counts)
	println(apply ? "$nbUpd producers updated." : "Dry run: nothing written.", " Report: ", args["out"])
end

function main(argv=ARGS)
	args = parse_commandline(argv)
	db = OpenProduct.get_connection(Main.ROOT_PATH)
	try
		checkSirets(db, args)
	finally
		DBInterface.close!(db)
	end
end

end # module CheckProducersFromSiret

# Run only when started as a script, not when included by checkProducers.jl.
if abspath(PROGRAM_FILE) == @__FILE__
	CheckProducersFromSiret.main(ARGS)
end
