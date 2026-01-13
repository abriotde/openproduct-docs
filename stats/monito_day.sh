#!/bin/bash

PRODUCTION_DIR=/home/kaja9241/public_node

cd ${0/monito_day.sh/}/..
source scripts/config.sh
SCRIPT_PATH="./scripts"

cd $SCRIPT_PATH
./parseLogs.jl
if [ $? -ne 0 ]; then
	echo "Fail run ./parseLogs.jl"
fi

./pg_exec.sh ./monito_day.sql


