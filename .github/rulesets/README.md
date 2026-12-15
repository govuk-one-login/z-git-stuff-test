## List rulesets

`gh ruleset list`

## Upload a ruleset

```
gh api --method POST -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2026-03-10" /repos/$( gh repo view --json nameWithOwner --jq '.nameWithOwner' )/rulesets --input rs_enforce_signed.json

gh api --method POST -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2026-03-10" /repos/$( gh repo view --json nameWithOwner --jq '.nameWithOwner' )/rulesets --input rs_protect_main.json
```

## Delete a ruleset

```
gh api --method DELETE -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2026-03-10" /repos/$( gh repo view --json nameWithOwner --jq '.nameWithOwner' )/rulesets/nnn
```
