# Importer common module (OPS-C-010, OPS-D-014). Include after connect.jl.
using ArgParse
import DBInterface, HTTP

# Options common to every importer; `extra(settings)` may add source-specific ones.
function importer_args(description::AbstractString; extra=nothing)
	s = ArgParseSettings(description=description)
	@add_arg_table! s begin
		"--limit"
			help = "Import at most this number of producers (0 = no limit)."
			arg_type = Int
			default = 0
		"--dry-run"
			help = "Parse and print the producers, do not write in the database."
			action = :store_true
		"--delay"
			help = "Seconds to wait between items."
			arg_type = Float64
			default = 0.3
	end
	isnothing(extra) || extra(s)
	parse_args(s)
end

# Database connection opened on first use. Nothing in dry-run mode.
const _IMPORTER_DB = Ref{Any}(nothing)
function importer_db(args)
	args["dry-run"] && return nothing
	isnothing(_IMPORTER_DB[]) && (_IMPORTER_DB[] = OpenProduct.get_connection(ROOT_PATH))
	_IMPORTER_DB[]
end

# GET with time-out and retries; the body, or nothing if the status is not 200.
function http_get(url::AbstractString; headers=[], timeout=30, retries=3)::Union{String, Nothing}
	response = HTTP.get(url, headers; status_exception=false, request_timeout=timeout, retries=retries)
	response.status == 200 ? String(response.body) : nothing
end

# Parse each item and store the producer. `parser(item)` returns an OpenProductProducer or missing.
# An error on one item is reported and skipped. Returns the number of imported producers.
function import_producers(source_name::AbstractString, items, parser::Function, args; forceInsert=false, forceUpdate=false)::Int
	list = args["limit"] > 0 ? collect(items)[1:min(end, args["limit"])] : collect(items)
	db = importer_db(args)
	nb = 0
	for (i, item) in enumerate(list)
		try
			producer = parser(item)
			if !ismissing(producer) && !isnothing(producer)
				if args["dry-run"]
					println(producer)
					nb += 1
				else
					id = insertOnDuplicateUpdate(db, producer; forceInsert=forceInsert, forceUpdate=forceUpdate)
					id <= 0 ? println("Fail insert producer : ", producer) : (nb += 1)
				end
			end
		catch err
			println("ERROR ", source_name, " ", item, " : ", err)
		end
		args["delay"] > 0 && sleep(args["delay"])
	end
	println(nb, "/", length(list), " producers.")
	isnothing(_IMPORTER_DB[]) || (DBInterface.close!(_IMPORTER_DB[]); _IMPORTER_DB[] = nothing)
	nb
end

# Clean exit when a source is unreadable (no stack trace).
function importer_fail(msg::AbstractString)
	println(stderr, "SOURCE UNAVAILABLE : ", msg)
	exit(1)
end

# postCode returned by the library (String or integer) as Int32, missing if unusable.
function postcode_int32(postCode)::Union{Missing, Int32}
	postCode isa Integer && return postCode > 0 ? Int32(postCode) : missing
	postCode isa AbstractString || return missing
	m = match(r"^\s*(\d{4,5})\s*$", postCode)
	isnothing(m) ? missing : parse(Int32, m.captures[1])
end
