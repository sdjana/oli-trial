# oli-deploy: deploying Oli releases to DCAS AWS accounts

This repository deploys signed Oli releases to the DCAS AWS accounts from GitHub Actions. D2Sol publishes each
release here as a GitHub Release. You decide which release goes to which environment, and GitHub holds the
deployment until the approvers you configured say yes. This guide is for the DCAS infrastructure team.

What is in the repository:

| Path | Owner | What it is |
|---|---|---|
| `.github/workflows/deploy.yml` | D2Sol (kit) | The deploy workflow. Started by hand (`workflow_dispatch`). |
| `.github/workflows/check.yml` | D2Sol (kit) | Pull request check: environment list matches the files, every environment resolves. No AWS. |
| `tools/`, `keys/` | D2Sol (kit) | Verifier, guards, and the pinned release public key. Change only through a kit pull request. |
| `accounts/<tier>.env` | You | One file per AWS account: tier, role ARNs, network, shared services. |
| `environments/<NAME>.env` | You | One file per environment. The file name is the GitHub Environment name. |
| `.github/CODEOWNERS` | You | Who must review changes to the files above. |
| `KIT_VERSION` | D2Sol (kit) | Kit version and `MIN_PLATFORM_VERSION`. |

Kit updates overwrite the shipped `*.example` files; only your `*.env` files and `.github/CODEOWNERS` are protected. Do not keep your own values in a `.example` file.

Files `accounts/*.env.example` and `environments/EXAMPLE.env.example` are templates. Copy a template to its real
name and fill it in; D2Sol never overwrites your real files. `.github/CODEOWNERS` is not a template: it ships
with `@YOUR-ORG/...` placeholders and you edit it in place (checklist item 1).

## How a deploy works

1. Someone runs the **deploy** workflow (Actions tab, Run workflow) on `main` and picks a release tag and an
   environment.
2. The **resolve** job (no AWS access, no approval) finds the environment's account, checks the GitHub
   Environment's protection, downloads the release, verifies the signature with the pinned key, and, for the prod
   tier, checks the promotion gate.
3. The **deploy** job waits for the GitHub Environment's reviewers. After approval it gets short-lived AWS
   credentials for the account's deploy role, verifies the release again, and runs the package's `oli-deploy.sh`.
4. The result is recorded as a GitHub deployment on the environment.

Nothing deploys from a branch, a pull request or a schedule. Only `workflow_dispatch` on `main` runs a deploy.

## One-time setup checklist

Do these in order. Items marked **(prod)** are not optional for the production tier.

### 1. GitHub Enterprise Server

- [ ] Confirm the GHES version. Find out whether runner groups can be restricted to selected workflows, whether
      immutable releases are available, and whether tag rulesets are available.
- [ ] Create or choose an organization for the repository `oli-deploy` (runner groups need one). Enable Actions;
      allow `actions/checkout` (or mirror it).
- [ ] Create the repository `oli-deploy` and give it a `main` branch. A first delivery needs `main` to exist:
      initialise the repository with a README.
- [ ] Branch protection (or a ruleset) on `main`: pull request required, code-owner review required, no direct
      pushes.
- [ ] Tag ruleset for `dcas-v*`: only the D2Sol publisher account may create; nobody may update or delete.
- [ ] A GHES account for the D2Sol publisher with write access to `oli-deploy` and nothing else.
- [ ] First delivery: edit `.github/CODEOWNERS` in place. It holds `@YOUR-ORG/...` placeholders, and until you replace them with your teams, required code-owner review on `main` cannot be satisfied. Name your teams: production approvers and the D2Sol release owner for
      `accounts/prod.env`, `environments/PROD.env`, `.github/`, `tools/` and `keys/`.

### 2. Runners

- [ ] Runner groups `oli-nonprod`, `oli-preprod`, `oli-prod`, each limited to this repository.
- [ ] Image: bash, AWS CLI v2, Node 22, jq, openssl 3, unzip, zip, curl, gh; runner version 2.330 or later.
- [ ] Network: the GHES host, and the AWS regional endpoints (STS, CloudFormation, S3, Lambda, DynamoDB, EC2, IAM,
      KMS, Secrets Manager, Logs, API Gateway, EventBridge, EFS, OpenSearch control plane; FIPS variants where
      used) through the transit gateway.
- [ ] **(prod)** A separate runner instance for prod with its own instance role and security group. Do not use
      the general Shared Services instance role.
- [ ] Do not set proxy variables (`HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY` and similar) in the runner's
      environment. `tools/guard-env.sh` refuses them and the deploy stops. Route traffic at the network level.
- [ ] Chain mode only: restrict the runner group to `deploy.yml` on `refs/heads/main` (GHES workflow access
      restriction). In chain mode the runner's instance role is the credential, so any workflow that lands on the
      runner could assume the deploy role without approval. If GHES cannot restrict the group, use `oidc`.
      **(prod)** One of these two must hold before the first prod deploy.

### 3. Repository variable

- [ ] Set the repository variable `OLI_RESOLVE_RUNS_ON` to a JSON `runs-on` value, for example
      `{"group":"oli-nonprod"}`. It places the resolve job and the check workflow. It is required: when it is
      missing the workflow fails before any step runs. Point it at a runner group or label that can assume no
      deploy role: the resolve job and the pull request check run there. In chain mode it must not be a
      deploy-role runner group.

### 4. Each AWS account (nonprod, preprod, prod)

- [ ] Name or create a permissions boundary policy for roles the CloudFormation service role creates.
- [ ] Apply D2Sol's `bootstrap-account.yaml` (from the platform deploy kit). It creates `OliDeployRole<suffix>`
      and `OliCfnServiceRole<suffix>`; use the suffix `-gh-<tier>`, so the roles are `OliDeployRole-gh-nonprod`,
      `OliDeployRole-gh-preprod`, `OliDeployRole-gh-prod` and the matching `OliCfnServiceRole-gh-<tier>`. Trust:
      - `oidc`: the GHES OIDC provider, with the trust pinned to
        `repo:<owner/repo>:environment:<name>` for each environment of that tier. The stack takes at most four
        environment names per deploy role.
      - `chain`: the tier's runner role plus an ExternalId.
- [ ] Decide which shared VPC endpoints each stack reuses and set `SHARED_VPCE_MODE` and the `CREATE_*` flags in
      the account file. If the Lambda endpoint policy was edited by hand, replace it with a role-name pattern
      (`SmartInsights-*`) or full access.
- [ ] Per environment: its own app secrets, hostnames and ACM certificate, Entra redirect URIs, an OpenSearch
      index prefix and domain access policy entry, and the Curam properties that point at the environment.
- [ ] Optional: one Oracle Instant Client EFS per account instead of one per stack.

Per-tier deploy roles in one AWS account do not isolate the tiers: either role can change either stack. Production
needs its own AWS account per tier.

### 5. Account and environment files

- [ ] For each account: copy `accounts/<tier>.env.example` to `accounts/<tier>.env`; fill every `TODO-FILL`; set
      `ENVIRONMENTS` to the names of the environment files that deploy there, separated by spaces.
- [ ] For each environment: copy `environments/EXAMPLE.env.example` to `environments/<NAME>.env` (for example
      `PREPROD-TEST.env`); fill every `TODO-FILL`; set `ACCOUNT` to the account's id. The file name is the GitHub
      Environment name. `ENVIRONMENT` inside the file is the stack's environment name and may differ (a file
      `PREPROD-TEST.env` can say `ENVIRONMENT=TEST`, so an existing `TEST` stack keeps its name).
- [ ] Exactly one account file lists each environment, and its `ACCOUNT` equals the environment file's.
- [ ] Run `bash tools/gen-environment-choices.sh` to refresh the environment list in
      `.github/workflows/deploy.yml`, and commit the result. GitHub has no dynamic choices; `check.yml` fails when
      the list and the files disagree.
- [ ] Open the change as a pull request. `check.yml` runs on it.

### 6. GitHub Environments

Create one GitHub Environment per environment file, with the same name. Protection by tier:

| Tier | Deployment branches | Required reviewers |
|---|---|---|
| nonprod | `main` (the "protected branches" policy is also accepted) | none (one is optional) |
| preprod | `main` | at least 1 |
| prod | `main` | at least 2, and prevent self-review |

- [ ] Deployment branches: use **selected branches and tags** (custom policy) with exactly one entry, the branch
      `main`. For preprod and prod, `tools/gh-env-protection.sh` refuses anything else.
- [ ] Required reviewers as in the table. **(prod)** Turn on prevent self-review (`prevent_self_review`).
- [ ] `MIN_REVIEWERS` in the account file is the minimum number of eligible reviewers on the required-reviewers
      rule. GitHub itself requires one approval from them. Keep `MIN_REVIEWERS` equal to what the table says; prod
      must be 2 or more.
- [ ] Chain mode only: add the secret `AWS_EXTERNAL_ID` to each Environment. It is an Environment secret, never a
      repository secret, so only an approved job receives it. `oidc` needs no secret.

### 7. First checks

- [ ] Run **deploy** with `plan_only` on one nonprod environment. Read the change set in the job summary.
- [ ] The first deploy to an existing stack gives it a CloudFormation service role. Always run `plan_only` first
      for an existing stack and read what will change.

## Where the main-only rule lives

The rule "only `main` can deploy" is enforced by GitHub, not by the workflow text:

- Each Environment's deployment branches are a custom policy with exactly one branch, `main`.
- In `oidc` mode the AWS trust pins `repo:<owner/repo>:environment:<name>`, a claim only an approved job of that
  Environment receives.
- `AWS_EXTERNAL_ID` is an Environment secret.
- In `chain` mode the runner group must be restricted to `deploy.yml` on `refs/heads/main`, because the runner's
  instance role is the credential.

The workflow also checks `refs/heads/main` and `workflow_dispatch` at the start of each job. Treat that as a second
line, not the control.

Session lengths: an `oidc` session lasts 2 hours. A `chain` session lasts 1 hour (the AWS cap on role chaining),
so a chain-mode deploy must finish within an hour. Prefer `oidc`.

## Deploy a release

1. Actions, **deploy**, Run workflow, branch `main`.
2. Release: a tag such as `dcas-v1.0.0-p1.0.3` (from the Releases page).
3. Environment: pick one. Leave **plan_only** off for a real deploy.
4. Approvers approve the held job in the run. For prod, compare the zip SHA-256 in the run summary with the one in
   D2Sol's release notice before approving.

The deploy runs `oli-deploy.sh` with the environment's stack name and writes a summary to the run page.

**Prod needs a pre-prod deployment first.** The promotion gate passes only when the same release tag and the same
zip were deployed to a pre-prod environment (as your account files place it) and that environment's latest
deployment of them has status `success`. A plan-only run never counts, and a success of a different zip never
counts. Only deployments the workflow itself created count: the gate reads the deployment's creator and accepts
only `github-actions[bot]` (the workflow creates its deployments with `GITHUB_TOKEN`), so a deployment someone
with write access creates through the API never opens the gate. On GitHub Enterprise Server the `GITHUB_TOKEN`
login is also `github-actions[bot]`; verify that on the first GHES pre-prod run (the deployment's creator in
`gh api repos/<owner>/oli-deploy/deployments`) before relying on the gate for prod.

## Plan only

Tick **plan_only**. The workflow still verifies the release, waits for approval where the environment requires it,
and creates and describes the CloudFormation change set. It never executes the change set. A plan-only run is
recorded as inactive and does not satisfy the promotion gate.

## Roll back

Deploy the previous release: run **deploy** with the earlier tag and the same environment. Older packages need to
satisfy `MIN_PLATFORM_VERSION` in `KIT_VERSION`; a package below it is refused. Run `plan_only` first when the
change is large. There is no separate rollback command.

## Add an environment

1. Prepare the environment in AWS: secrets, hostnames and certificate, Entra redirect URIs, OpenSearch index
   prefix and access policy, Curam properties.
2. Copy `environments/EXAMPLE.env.example` to `environments/<NAME>.env` and fill it in.
3. Add `<NAME>` to `ENVIRONMENTS` in the account file for its account.
4. Run `bash tools/gen-environment-choices.sh` and commit the updated `deploy.yml`.
5. `oidc` mode: add the environment name to the account's bootstrap stack (`AllowedEnvironments`, at most four per
   deploy role) so the trust pins `repo:<owner/repo>:environment:<NAME>`.
6. Create the GitHub Environment `<NAME>` with the protection for its tier (section 6).
7. Open a pull request, get code-owner review, merge to `main`. Then run **deploy** with `plan_only`.

## Refusals and what to do

A refusal names the check or the key, never the value. Fix the named item and run again.

| What the run says | What it means | What to do |
|---|---|---|
| The workflow fails before any step, at job setup | `OLI_RESOLVE_RUNS_ON` is not set or is not JSON | Set the repository variable (setup step 3). |
| deploy runs only from workflow_dispatch on refs/heads/main | The run started from another branch or trigger | Run it from `main` with Run workflow. |
| Steering environment variables refused | A runner variable such as a proxy, an AWS endpoint override or a loader variable is set | Remove it from the runner environment. Route traffic in the network instead of proxy variables. |
| no environment file for this environment | `environments/<NAME>.env` is missing, or the case differs | Add the file; names match exactly. |
| no account file lists this environment / more than one account file lists this environment | `ENVIRONMENTS` lists it nowhere, or in two files | List it in exactly one account file. |
| ACCOUNT differs between the environment file and the account file | The two `ACCOUNT` values disagree | Correct one of them. |
| TIER, AWS_AUTH_MODE, RUNS_ON or AWS_REGION is not valid | A required account key is missing or malformed | Fix the key named. `RUNS_ON` is single-quoted JSON. |
| OLI_DEPLOY_ROLE_ARN is in a different account than ACCOUNT | The role ARN is for another account | Use the account's own role ARN. |
| prod needs MIN_REVIEWERS >= 2 | A prod account file sets fewer than 2 | Set `MIN_REVIEWERS=2` or more. |
| environment is not configured in GitHub | There is no GitHub Environment of that name | Create it (setup step 6). |
| the environment's deployment branches are not restricted to main | The Environment allows other branches, or no custom policy | Set a custom policy with the single branch `main`. |
| environment has no required reviewers rule / fewer required reviewers than MIN_REVIEWERS | Reviewers are missing (preprod and prod) | Add the reviewers or correct `MIN_REVIEWERS`. |
| environment does not prevent self-review | prod without prevent self-review | Turn on prevent self-review. |
| the release is a draft / must have exactly 4 assets | The release is not a complete published one | Ask D2Sol to publish it again as a new release. Never edit a release. |
| the release failed verification | The signature or checksums do not match the pinned key | Do not deploy. Tell D2Sol. |
| the deploy-class guard refused the release | The environment is `DEPLOY_CLASS=dev`, or the package is not a signed release | Use `DEPLOY_CLASS=release`; deploy a release tag. |
| package platform is older than the kit's minimum | The package predates `MIN_PLATFORM_VERSION` | Deploy a newer release. |
| the release tag does not match the manifest | The tag and the signed manifest disagree | Do not deploy. Tell D2Sol. |
| no successful pre-prod deployment of this release and zip | The prod promotion gate failed | Deploy the same release to a pre-prod environment first, successfully (not plan only). |
| AWS_EXTERNAL_ID is not set | Chain mode without the Environment secret | Add the Environment secret (setup step 6). |
| the job has no id-token permission / the GitHub OIDC token request failed | OIDC mode, and the OIDC token was not available | Check GHES OIDC is enabled and the job is the deploy job. |
| the sts request failed / the new credentials are not a session of the deploy role | AWS refused the assume-role, or it returned another identity | Check the role's trust policy (environment name, issuer or runner role, ExternalId) and that the role ARN is right. |
| the account file's ENVIRONMENTS does not list this environment | The deploy job re-resolved and found the account file changed | Fix `ENVIRONMENTS`; run again. |
| zip entry refused (absolute path, `..`, symlink) | The package has an unsafe entry | Do not deploy. Tell D2Sol. |
| Fork pull requests fail check.yml | Repository variables are not passed to forks, so `OLI_RESOLVE_RUNS_ON` is empty | Expected: it fails closed. Open the pull request from a branch of this repository. |

A `TODO-FILL` left in an account or environment file is refused later, when the package renders its variables,
which is after the approval. Fill every one before approving.

## Receiving kit updates

D2Sol delivers kit updates as a pull request on a branch named `kit/<version>-<commit>`. The pull request changes
only D2Sol-owned files (workflows, `tools/`, `keys/`, `KIT_VERSION`, this guide) and adds any missing template.
Your account files, environment files and `CODEOWNERS` are not touched. Review and merge it like any other change.
