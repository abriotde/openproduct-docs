#!/usr/bin/env julia
#=
	Check the web-sites of producers (website_status) and swap website_1 with website_2/3 when
	website_1 is not ok but another one is.

	Default = dry run (SQL only printed). Add --apply to update the DB.

	Usage:
		julia checkProducersFromWebSites.jl [--apply] [--all]

	As a library (see checkProducers.jl): include this file, then call
		CheckProducersFromWebSites.checkWebSites(db, args)
	with an open connection and the options of parse_commandline (Dict). Nothing runs on include.
=#
# Bootstrap once per process: connect.jl defines OpenProduct, ROOT_PATH ... in Main.
isdefined(Main, :OpenProduct) || include("connect.jl")

module CheckProducersFromWebSites
using ArgParse
import DBInterface
import ..OpenProduct

sqlLiteral(s) = "'"*replace(s, "'" => "''")*"'"
isBlank(w) = ismissing(w) || isnothing(w) || strip(string(w)) == ""

# Dry run: the SQL is only printed. With apply it is also executed.
function updateWebsiteStatus(db, apply, id, websiteStatus)
	sql2 = "UPDATE producers SET website_status='"*websiteStatus*"' WHERE id="*string(id)
	println("SQL:",sql2,";")
	apply && DBInterface.execute(db, sql2)
end

# website_1 is not ok and website_<n> is: website_<n> becomes website_1 (with https:// added if
# missing), the old website_1 goes to website_<n>, and website_status is 'ok'.
function swapWebsite(db, apply, id, n, newUrl)
	col = "website_"*string(n)
	# `col=website_1` must come first: MySQL evaluates assignments left to right (PostgreSQL always
	# uses the old row values, so the order does not matter there).
	sql2 = "UPDATE producers SET "*col*"=website_1, website_1="*sqlLiteral(newUrl)*", website_status='ok' WHERE id="*string(id)
	println("SQL:",sql2,";")
	apply && DBInterface.execute(db, sql2)
end

function parse_commandline(argv=ARGS)
	s = ArgParseSettings()
	@add_arg_table! s begin
		"--apply"; help = "Write in DB (default: dry run, SQL only printed)"; action = :store_true
		"--all"; help = "Check all websites, not only those with website_status='unknown'"; action = :store_true
	end
	parse_args(argv, s)
end

# args: Dict with the keys of parse_commandline ("apply", "all").
# The connection is opened and closed by the caller.
function checkWebSites(db, args)
	apply = args["apply"]
	all = args["all"]
	println(apply ? "MODE: APPLY (DB will be updated)" : "MODE: DRY RUN (use --apply to update DB)")
	statusFilter = all ? "" : "AND website_status='unknown'"
	sql = """SELECT id, company_name, website_1, website_2, website_3, website_status
			FROM producers
			WHERE (website_1 IS NOT NULL AND website_1!='')
				$statusFilter
				AND status not in ('hs','hors-sujet')
			ORDER BY id
		"""
	res = DBInterface.execute(db, sql)
	for websiteParams in res
		id = websiteParams.id
		website = websiteParams.website_1
		# The lib rewrites a scheme-less website_1 in DB when given a connection: only with --apply.
		websiteStatus = OpenProduct.getWebSiteStatus(website, dbConnection=apply ? db : nothing)
		# website_1 not ok: try website_2 then website_3, swap with the first one that is ok.
		if websiteStatus != "ok"
			swapped = false
			for (n, other) in ((2, websiteParams.website_2), (3, websiteParams.website_3))
				isBlank(other) && continue
				otherUrl = strip(string(other))
				if !occursin(r"^https?://"i, otherUrl)
					otherUrl = "https://"*otherUrl
				end
				if OpenProduct.getWebSiteStatus(otherUrl) == "ok"
					println("URL:", website, " => ", websiteStatus, "; swap with website_", n, ": ", otherUrl)
					swapWebsite(db, apply, id, n, otherUrl)
					swapped = true
					break
				end
			end
			swapped && continue
		end
		# With --all, only report/update when the status changes.
		if websiteStatus != "unknown" && (!all || string(websiteParams.website_status) != websiteStatus)
			println("URL:", website, " => ", websiteStatus)
			updateWebsiteStatus(db, apply, id, websiteStatus)
		end
	end
end

function main(argv=ARGS)
	args = parse_commandline(argv)
	db = OpenProduct.get_connection(Main.ROOT_PATH)
	try
		checkWebSites(db, args)
	finally
		DBInterface.close!(db)
	end
end

end # module CheckProducersFromWebSites

# Run only when started as a script, not when included by checkProducers.jl.
if abspath(PROGRAM_FILE) == @__FILE__
	CheckProducersFromWebSites.main(ARGS)
end
