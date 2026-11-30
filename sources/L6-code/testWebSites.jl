#!/usr/local/bin/julia
using ArgParse
import HTTP, JSON, URIs
using Cascadia
DEBUG = false

import DBInterface

include("connect.jl")
# import OpenProduct
dbConnection = OpenProduct.get_connection(ROOT_PATH)

function updateWebsiteStatus(id, websiteStatus)
	sql2 = "UPDATE producers SET website_status='"*websiteStatus*"' WHERE id="*string(id)
	println("SQL:",sql2,";")
	# DBInterface.execute(dbConnection, sql2)
end
function testWebsites()
	sql = """SELECT id, company_name, website_1, website_status
			FROM producers
			WHERE (website_1 IS NOT NULL AND website_1!='')
				AND website_status='unknown'
				AND status not in ('hs','hors-sujet')
			ORDER BY id
		"""
	res = DBInterface.execute(dbConnection, sql)
	for websiteParams in res
		id = websiteParams.id
		website = websiteParams.website_1
		websiteStatus = OpenProduct.getWebSiteStatus(website, dbConnection=dbConnection)
		if websiteStatus != "unknown"
			println("URL:", website, " => ", websiteStatus)
			updateWebsiteStatus(id, websiteStatus)
		end
	end
end

testWebsites()


DBInterface.close!(dbConnection)

