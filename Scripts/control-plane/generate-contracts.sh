#!/bin/zsh
# Regenerates the contract codecs and models from the C# contract records, the
# core's OhmKernel.Contracts namespace: the core's ContractCodec, the two Swift
# files under OhmShared/Infrastructure/Core/Generated,
# OhmContracts/include/ohm_contracts.h and the C++ engine codec
# OhmContracts/include/ohm_engine_contract.h. Pass --check to verify that
# they are current without writing anything.
set -euo pipefail

repository_root="${0:A:h:h:h}"
dotnet run --project "$repository_root/OhmKernel/tools/OhmKernel.Generator" --nologo -- --root "$repository_root" "$@"
