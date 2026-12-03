#!/bin/bash
# Exercise multi-formula resolution and publication through the signed app.
set -euo pipefail
prefix=/opt/bru
"$prefix/bin/bru" install hashicorp/tap/terraform-ls hashicorp/tap/packer
for name in terraform-ls packer; do
    keg=$(cd "$prefix/opt/tap.hashicorp.$name" && pwd -P)
    [[ "$keg" == "$prefix/pkg/tap.hashicorp.$name/"* ]]
    [[ "$prefix/bin/$name" -ef "$keg/bin/$name" ]]
    [[ "$(stat -f '%u:%Lp' "$keg/bin/$name")" == "0:555" ]]
    version=$(CHECKPOINT_DISABLE=1 "$prefix/bin/$name" --version)
    [[ "$version" == *"${keg##*/}"* ]]
    echo "$version"
done
for file in etc/bash_completion.d/packer share/zsh/site-functions/_packer share/fish/vendor_completions.d/packer.fish; do
    cmp "$keg/$file" "$prefix/$file"
    grep -Fq "$prefix/opt/tap.hashicorp.packer/bin/packer" "$prefix/$file"
done
