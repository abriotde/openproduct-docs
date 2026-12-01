#!/usr/bin/env julia
#=
	Run the producer checks one after the other, in the same process and with ONE database
	connection (Julia start-up and connection are slow, so nothing is restarted):
	 1. checkProducersFromSiret.jl    (siret_status, status 'hs' for closed companies)
	 2. checkProducersFromWebSites.jl (website_status, website_1 <-> website_2/3 swap)

	Default = dry run (nothing written). Add --apply to update the DB.
	Without --all only the producers still to decide are checked (siret_status NULL/unknown,
	website_status unknown). With --all every producer is checked again (recheck for the
	SIRET check, all for the web-site check) and the SIRET limit is lifted unless --limit is given.

	Usage:
		julia checkProducers.jl [--apply] [--all] [--limit 100]
=#
using ArgParse
import DBInterface

include("connect.jl")   # defines OpenProduct, ROOT_PATH ... once for both checks
include("checkProducersFromSiret.jl")
include("checkProducersFromWebSites.jl")

function parse_commandline(argv=ARGS)
	s = ArgParseSettings()
	@add_arg_table! s begin
		"--apply"; help = "Write in DB (default: dry run)"; action = :store_true
		"--all"; help = "Check all producers, not only those not yet decided"; action = :store_true
		"--limit"; help = "Max number of producers for the SIRET check (default 100, none with --all)"; arg_type = Int; default = 0
	end
	parse_args(argv, s)
end

function checkProducers(argv=ARGS)
	args = parse_commandline(argv)
	apply = args["apply"]
	all = args["all"]
	limit = args["limit"] > 0 ? args["limit"] : (all ? 1_000_000 : 100)

	siretArgs = Dict{String,Any}(
		"apply" => apply,
		"limit" => limit,
		"id" => 0,
		"recheck" => all, 
		"reinit" => false, 
		"out" => "checkProducersFromSiret.csv"
	)
	webArgs = Dict{String,Any}("apply" => apply, "all" => all)

	db = OpenProduct.get_connection(ROOT_PATH)
	failed = String[]
	try
		# Both checks always run; the exit code is non-zero if one of them failed.
		for (name, check, checkArgs) in (
				("checkProducersFromSiret", CheckProducersFromSiret.checkSirets, siretArgs),
				("checkProducersFromWebSites", CheckProducersFromWebSites.checkWebSites, webArgs))
			println("==> ", name)
			try
				check(db, checkArgs)
			catch err
				println("ERROR in ", name, ": ", sprint(showerror, err, catch_backtrace()))
				push!(failed, name)
			end
		end
	finally
		DBInterface.close!(db)
	end
	isempty(failed) || exit(1)
end

if abspath(PROGRAM_FILE) == @__FILE__
	checkProducers()
end
