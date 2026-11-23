
import LibPQ
using Memoize

ENV="dev"
ENV_FILE = "../.env.production"
if isfile(ENV_FILE)
	println("Production environment")
	ENV="prod"
else
	println("Development environment/")
	ENV_FILE = "../.env.local"
end

CURDIR=pwd()
ROOT_PATH = ".."
if ENV=="dev"
	ROOT_PATH = "../../openproduct-web-svelte4"
end

include(ROOT_PATH*"/../OpenProduct.jl/src/OpenProduct.jl")
# "../../openproduct-web-svelte4/.env.local"



using .OpenProduct
# OpenProduct.GetConnection() = get_connection()

