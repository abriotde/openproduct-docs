# Bootstrap (OPS-C-001): choose dev/prod, load the OpenProduct library.
# All paths are computed from this file's folder: the working directory does not matter.
import LibPQ
using Memoize

OP_ENV = "dev"
OP_ENV_FILE = joinpath(@__DIR__, "../../.env")
if isfile(OP_ENV_FILE)
	println("Production environment")
	OP_ENV = "prod"
else
	println("Development environment")
	OP_ENV_FILE = normpath(joinpath(@__DIR__, "../../../openproduct-web-svelte4/.env.local"))
end

CURDIR = pwd()
ROOT_PATH = normpath(joinpath(@__DIR__, ".."))
if OP_ENV == "dev"
	ROOT_PATH = normpath(joinpath(@__DIR__, "../../../openproduct-web-svelte4"))
end

include(normpath(joinpath(ROOT_PATH, "../OpenProduct.jl/src/OpenProduct.jl")))

using .OpenProduct
