#!/bin/zsh
set -euo pipefail

repository_root="${0:A:h:h:h}"
cd "$repository_root/OhmKernel"

tests="tests/OhmKernel.Tests/OhmKernel.Tests.csproj"
generator="tools/OhmKernel.Generator/OhmKernel.Generator.csproj"
# OhmKernel.Tests references OhmKernel, OhmKernel.Native, and OhmKernel.Generator,
# so one restore covers every project formatted and executed below.
dotnet restore "$tests" --nologo

for project in src/OhmKernel/OhmKernel.csproj src/OhmKernel.Native/OhmKernel.Native.csproj "$generator" "$tests"; do
  # One invocation per project runs whitespace, style, and analyzer checks in a single workspace load.
  dotnet format "$project" --verify-no-changes --no-restore --verbosity quiet
done

dotnet run --project "$generator" --no-restore --nologo -- --root "$repository_root" --check
