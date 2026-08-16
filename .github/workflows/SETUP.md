# Salesforce CI/CD with GitHub Actions — Setup Guide (No Third-Party Plugins)

This pipeline uses only the Salesforce CLI (`sf`), plain `git`, and GitHub-owned
actions (`actions/checkout`, `actions/upload-artifact`) plus the `gh` CLI that
ships preinstalled on GitHub runners.

---

## 1. Repository layout

```
.
├── .github/
│   └── workflows/
│       ├── pr-validate.yml      # Validate-only on Pull Requests
│       └── deploy.yml           # Quick Deploy / delta deploy on merge
├── scripts/
│   └── build-delta.sh           # Native git-diff delta builder
├── force-app/                   # SFDX source format
└── sfdx-project.json
```

## 2. Branching model and org mapping

| Branch    | Purpose                | Target org | GitHub Environment |
|-----------|------------------------|------------|--------------------|
| feature/* | Developer work         | (scratch/dev sandbox, local) | — |
| develop   | Integration            | SIT sandbox | `SIT`  |
| release   | Release stabilization  | UAT sandbox | `UAT`  |
| main      | Production truth       | Production  | `PROD` |

Flow: `feature/* → develop → release → main`, PRs only, no direct pushes.

## 3. Salesforce side — one Connected App per org (JWT Bearer Flow)

1. Generate a certificate and private key (once per environment):
   ```bash
   openssl req -newkey rsa:2048 -nodes -keyout server.key -x509 -days 365 -out server.crt
   ```
2. In each target org: **Setup → App Manager → New Connected App**
   - Enable OAuth Settings; callback URL `http://localhost:1717/OauthRedirect`
   - Enable **Use digital signatures** and upload `server.crt`
   - OAuth scopes: `api`, `refresh_token, offline_access`
3. **Manage → Edit Policies**: Permitted Users = *Admin approved users are
   pre-authorized*; assign a **dedicated integration user's** profile or a
   permission set. Use a least-privilege integration user (API Enabled,
   Modify Metadata Through Metadata API Functions), not a personal admin login.
4. Note the **Consumer Key** (client id).

## 4. GitHub side — Environments and Secrets

Create three **Environments** (Repo → Settings → Environments): `SIT`, `UAT`,
`PROD`. In each, add these secrets:

| Secret            | Value                                              |
|-------------------|----------------------------------------------------|
| `SF_CLIENT_ID`    | Connected App consumer key for that org            |
| `SF_JWT_KEY`      | Full contents of `server.key` for that org         |
| `SF_USERNAME`     | Integration user username in that org              |
| `SF_INSTANCE_URL` | `https://test.salesforce.com` (sandboxes) or `https://login.salesforce.com` (prod) |

On the `PROD` environment additionally configure:
- **Required reviewers** — release manager approval gate before the deploy job runs
- **Deployment branches** — restrict to `main` only

## 5. Branch protection via Rulesets

Repo → Settings → Rules → Rulesets. For `develop`, `release`, `main`:
- Require a pull request before merging (≥1 approval; require re-approval on new commits)
- Require status checks to pass: `validate`
- Block force pushes and deletions
- Require linear history (recommended with squash merges)

## 6. How the pipeline behaves

**On Pull Request** (`pr-validate.yml`):
1. Maps the PR base branch to the target environment (org).
2. Builds a **delta** of changed metadata with `git diff` against the merge base.
3. Runs `sf project deploy validate` (check-only) with Apex tests —
   `RunSpecifiedTests` (derived from changed classes) for SIT/UAT,
   `RunLocalTests` for PROD validations.
4. Posts the returned **validation Job ID (0Af…)** as a PR comment.

**On merge** (`deploy.yml`):
1. Looks up the merged PR and extracts the last posted validation Job ID.
2. Attempts `sf project deploy quick --job-id …` — this deploys the exact
   package that was already validated with tests, so it completes in seconds
   and guarantees "what you validated is what you deploy".
3. If quick deploy is unavailable (ID expired >10 days, org changed, direct
   push), it **falls back** to a fresh delta deployment with `RunLocalTests`.
4. Deployments per branch are serialized via a concurrency group.

## 7. Destructive changes

Deleting metadata cannot be done via source-dir delta deploys. The delta script
detects deleted files and emits a warning listing them. Handle them through a
controlled, separate step:

```bash
sf project deploy start \
  --metadata-dir destructive/ \
  --test-level RunLocalTests \
  --target-org target-org
```

where `destructive/` contains an empty `package.xml` and a
`destructiveChangesPost.xml`. Keep this as a manually-triggered
(`workflow_dispatch`) workflow gated by the PROD environment approval.

## 8. Extending later (still plugin-free)

- **Static analysis**: Salesforce Code Analyzer is an official Salesforce CLI
  plugin (`sf plugins install code-analyzer`) — first-party, add as a PR job.
- **Back-promotion**: after a hotfix to `main`, open an automated PR
  `main → release → develop` using `gh pr create` in a workflow.
- **Data/seeding jobs**: `sf data import tree` steps in lower environments.
