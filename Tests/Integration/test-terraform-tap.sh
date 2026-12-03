#!/bin/bash
# Run against the signed app; the normal package approval is required.
set -euo pipefail
prefix=/opt/bru
"$prefix/bin/bru" install hashicorp/tap/terraform
keg=$(cd "$prefix/opt/tap.hashicorp.terraform" && pwd -P)
[[ "$keg" == "$prefix/pkg/tap.hashicorp.terraform/"* ]]
[[ "$("$prefix/bin/terraform" version -json | /usr/bin/plutil -extract terraform_version raw -o - -)" == "${keg##*/}" ]]
[[ "$(stat -f '%u:%Lp' "$keg/bin/terraform")" == "0:555" ]]
for file in etc/bash_completion.d/terraform share/zsh/site-functions/_terraform share/fish/vendor_completions.d/terraform.fish; do
    cmp "$keg/$file" "$prefix/$file"
done
