---
name: infra-change
description: Make a change to the localstack Komodo stacks through the implement → test → approve → push → smoke-test flow. Use when the user asks to add, change or remove a service, route, volume or network in this repo.
argument-hint: <describe the infrastructure change>
---

Run this flow for the request: **$ARGUMENTS**

A push to `master` makes Komodo redeploy, so **pushing is deploying**. Never push without the user's explicit approval in this session.

## 1. Implement
Spawn the `infra-implementer` agent. Give it the request word for word, plus any context from the conversation (IPs, ports, image names the user mentioned). Keep its agent ID so you can send it follow-ups.

## 2. Test (pre-deploy)
Spawn the `infra-tester` agent with `Mode: pre-deploy`, the original request, and the implementer's report. Don't summarize the diff for it; it reads the diff itself.

## 3. Fix loop (at most 2 rounds)
If the verdict is FAIL, use SendMessage to give the tester's findings introduced by the change to the implementer, then run a fresh pre-deploy test. After 2 failed rounds, stop and show the user the remaining findings.

## 4. Approval
On PASS or PASS-WITH-WARNINGS, show the user:
- The `git diff --stat` and a short summary of the change.
- The tester's verdict and any warnings.
- Any **manual prerequisites** (for example `docker volume create …` on the host, or new secrets to add in Komodo). These must be done before the push, or the deploy will fail.

Then ask whether to commit and push to `master`. Use AskUserQuestion with these options: push now / commit only / stop.

## 5. Commit and push (only after approval)
Commit only the files the implementer changed, with a short imperative message. Then `git push origin master`.

## 6. Test (post-deploy)
Services are served at `<name>.lab.craigrose.au`. Spawn `infra-tester` with `Mode: post-deploy` and the subdomains the change touched. Report the verdict.

If it fails, show the failures and suggest `git revert HEAD && git push` as the rollback. Wait for the user's approval before doing it.
