# Healthcare Data Platform on Azure (Contoso Health – 30-Day Readmissions)
 
An end-to-end, secure-by-default healthcare data platform on Azure. It ingests EHR and claims data, refines it with **Databricks + Unity Catalog** through a **medallion architecture**, serves **de-identified** marts through **Synapse serverless SQL**, and reports **30-day hospital readmission KPIs** in **Power BI**. All infrastructure is defined in **Bicep** and deployed through **GitHub Actions with OIDC** (no secrets).
 
> All data is **synthetic**, generated with [Synthea](https://github.com/synthetichealth/synthea). No real patient data is used.
 
![Architecture](docs/architecture.png)
 
---
 
## Highlights
 
- **Infrastructure as Code**: one Bicep template provisions the whole landing zone (ADLS Gen2, Data Factory, Databricks, Synapse, Key Vault, Log Analytics, alerts and a budget).
- **Medallion lakehouse**: `landing → bronze → silver → gold`. Only **gold** is de-identified; landing, bronze and silver hold PHI and stay restricted.
- **No keys anywhere**: shared-key/SAS access is disabled on the storage account. Every service uses its **managed identity + Azure RBAC**, and people sign in with Entra ID.
- **Data quality**: rule-based DQ checks run in Databricks. Failing rows go to a quarantine folder, and results are logged to `hdp.ops.dq_results`.
- **Idempotent loads**: Delta `MERGE` into silver, so re-running a day changes nothing.
- **Governance**: Unity Catalog storage credential, external locations and the `hdp` catalog.
- **CI/CD**: on a pull request, Bicep lint + build + `what-if`. On a merge to `main`, deploy to **dev**, then to **test** after a required approval.
- **Observability**: diagnostic logs to Log Analytics, KQL queries for pipeline runs, PHI access and Key Vault reads, plus an alert on failed ADF runs.
- **Cost control**: an Azure budget, a single-node Databricks cluster that auto-terminates, and pay-per-query Synapse serverless.
 
---
 
## Architecture
 
```mermaid
flowchart LR
    subgraph Sources
        EHR[EHR system<br/>FHIR R4 + CSV]
        CLM[Claims system<br/>CSV]
        REF[Reference data<br/>CSV]
    end
 
    subgraph ADLS["ADLS Gen2 lake"]
        L[landing]
        B[bronze<br/>raw, by ingest_date]
        S[silver<br/>cleaned, typed, PHI-minimised]
        G[gold<br/>de-identified star schema]
    end
 
    EHR & CLM & REF --> L
    L -- "ADF pl_ingest_landing_to_bronze<br/>daily trigger" --> B
    B -- "Databricks 01_bronze_to_silver<br/>DQ + MERGE" --> S
    S -- "Databricks 02_silver_to_gold" --> G
    G --> SYN[Synapse serverless SQL<br/>hdp_serving.rpt views]
    SYN --> PBI[Power BI<br/>DirectQuery]
 
    KV[Key Vault] -.-> ADLS
    LAW[Log Analytics] -.-> ADLS
```
 
| Layer | Service | What happens |
|---|---|---|
| Ingest | Azure Data Factory | `pl_ingest_landing_to_bronze` runs a `ForEach` over the sources (`ehr_csv`, `ehr_fhir`, `claims`, `reference`) and copies landing → bronze, partitioned by `ingest_date`. It runs on a daily trigger. |
| Store | ADLS Gen2 (HNS) | Containers `landing`, `bronze`, `silver`, `gold`, `synapse`. TLS 1.2, no public blob access, shared keys disabled. |
| Transform | Azure Databricks + Unity Catalog | Typing, PHI minimisation, DQ rules, `MERGE` into `hdp.silver`, and the gold star schema in `hdp.gold`. |
| Serve | Synapse serverless SQL | External data source on `gold`, with views in `hdp_serving.rpt`. |
| Report | Power BI | DirectQuery to Synapse, and DAX measures for the readmission KPIs. |
| Secure / Operate | Entra ID, Key Vault, Log Analytics, Azure Monitor | RBAC-only access, diagnostics, KQL queries, failure alert and budget. |
 
---
 
## Data Model
 
### Silver (`hdp.silver`)
`patients`, `encounters`, `conditions`, `organizations`, `payers`
 
Direct identifiers are **dropped on purpose**: SSN, driver's licence, passport, names, street address and latitude/longitude.
 
**Data-quality rules** (examples):
 
| Table | Rule |
|---|---|
| patients | `patient_id IS NOT NULL`, `birth_date <= current_date()` |
| encounters | PK/FK not null, `stop_ts >= start_ts`, `total_claim_cost >= 0` |
| conditions | `patient_id` and `snomed_code` not null |
| organizations / payers | primary key not null |
 
### Gold (`hdp.gold`): 30-day readmission star schema
- `dim_hospital`, `dim_payer`
- `dim_patient`: age band and chronic-condition count, with **no direct identifiers**
- `fact_inpatient_stay`: one row per inpatient stay, with an index-stay flag, `days_to_readmit` and `readmit_30d`
- `agg_readmission_monthly`: a de-identified aggregate for BI, with no patient-level rows
 
**Readmission rule (simplified, CMS-style):** an inpatient stay counts as a readmission index if the same patient has another inpatient admission 0–30 days after discharge. Stays that end in death are excluded as index stays.
 
### Power BI measures (`powerbi/measures.dax`)
`Index Stays`, `Readmissions`, `Readmission Rate`, `Total Cost`, `Avg Length of Stay`
 
With the default data (1,000 patients, seed 42) you should see roughly **853 index stays, 108 readmissions and a 12.7% readmission rate**.
 
---
 
## Repository Structure
 
```
.
├── .github/workflows/infra.yml         # CI/CD: lint/build/what-if on PR, deploy dev -> test on main
├── infra/main.bicep                    # Entire landing zone as code
├── databricks/
│   ├── 00_setup_unity_catalog.py       # Storage credential, external locations, catalog + schemas
│   ├── 01_bronze_to_silver.py          # Typing, PHI minimisation, DQ, quarantine, MERGE
│   ├── 02_silver_to_gold.py            # Star schema + readmission logic + BI aggregate
│   └── cluster-demo.json               # Single-node, auto-terminating cluster spec
├── sql/
│   ├── synapse_serverless_gold_views.sql   # hdp_serving database + rpt.* views over gold
│   └── demo_check.sql
├── powerbi/
│   ├── measures.dax                    # KPI measures
│   └── make-pbids.ps1                  # Generates a .pbids file with the Synapse connection pre-filled
├── monitoring/
│   ├── queries.kql                     # Pipeline runs, failed copies, PHI access, key/SAS attempts, Key Vault reads
│   └── run-queries.ps1                 # Runs all KQL queries from the CLI
├── scripts/
│   ├── deploy.ps1                      # Deploys the landing zone; writes outputs.json
│   ├── generate-data.ps1               # Generates synthetic patients with Synthea (CSV + FHIR R4)
│   ├── upload-to-landing.ps1           # Uploads data to the landing container with Entra ID auth
│   ├── run-ingestion.ps1               # Triggers the ADF pipeline and waits for it to finish
│   ├── run-synapse-sql.ps1             # Runs SQL on Synapse serverless with an Entra token
│   ├── setup-cicd-identity.ps1         # Entra app + federated credentials for GitHub OIDC
│   ├── demo-preflight.ps1              # Pre-demo health check (with -Fix / -StartCluster)
│   ├── make-data-pack.ps1              # Packages generated data so others can skip Synthea
│   └── teardown.ps1                    # Deletes the resource group
└── docs/                               # Handbook and portal build guide (PDF/DOCX)
```
 
---
 
## Getting Started
 
### Prerequisites
- An Azure subscription (Owner or Contributor + User Access Administrator on the target resource group)
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) with Bicep, signed in with `az login`
- PowerShell 5.1+ or PowerShell 7
- Java 17+ (only needed to generate data with Synthea)
- Power BI Desktop
 
### 1. Deploy the infrastructure
```powershell
./scripts/deploy.ps1 -Suffix <2-6 chars> -OwnerEmail you@example.com -Location eastus2
# preview only:
./scripts/deploy.ps1 -Suffix <suffix> -OwnerEmail you@example.com -WhatIf
```
This creates `rg-hdp-<env>-<suffix>` and writes `outputs.json` (git-ignored), which the other scripts read.
 
> If your region blocks Synapse SQL provisioning, pass `-SynapseLocation <another-region>`.
 
### 2. Generate and upload synthetic data
```powershell
./scripts/generate-data.ps1 -Patients 1000 -Seed 42
./scripts/upload-to-landing.ps1
```
 
### 3. Ingest landing → bronze
```powershell
./scripts/run-ingestion.ps1
```
 
### 4. Transform in Databricks
1. Create a cluster from `databricks/cluster-demo.json`.
2. Import and run the notebooks in order:
   - `00_setup_unity_catalog.py`: fill in the widgets from `outputs.json` (`storageAccountName`, `databricksAccessConnectorId`). Run it once, as a workspace admin.
   - `01_bronze_to_silver.py`
   - `02_silver_to_gold.py`
 
### 5. Serve with Synapse and report in Power BI
```powershell
./scripts/run-synapse-sql.ps1      # creates hdp_serving + rpt.* views and runs smoke tests
./powerbi/make-pbids.ps1           # double-click the generated .pbids to open Power BI Desktop
```
Then add the measures from `powerbi/measures.dax` to the `agg_readmission_monthly` table.
 
### 6. Monitor
```powershell
./monitoring/run-queries.ps1
```
 
### 7. Clean up
```powershell
./scripts/teardown.ps1
```
 
---
 
## CI/CD with GitHub Actions (OIDC)
 
The `infra` workflow runs whenever something under `infra/**` changes:
 
| Event | Jobs |
|---|---|
| Pull request | Bicep lint + build, and `what-if` against dev |
| Push to `main` | Deploy to **dev**, then to **test** after the required reviewer on the `test` environment approves |
 
**One-time setup**
1. Run `./scripts/setup-cicd-identity.ps1 -GitHubRepo <org>/<repo> -OwnerEmail <you>`. It creates an Entra app with **federated credentials** (no client secret) and grants it least-privilege roles on the CI resource groups only.
2. Add these repository **variables**: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `OWNER_EMAIL` and `DEPLOYER_OBJECT_ID`. Optionally add `SYNAPSE_LOCATION_DEV` and `SYNAPSE_LOCATION_TEST`.
3. Create GitHub environments `dev` and `test`, and add required reviewers on `test`.
 
---
 
## Security & Compliance Design
 
| Control | Implementation |
|---|---|
| Identity-only access | `allowSharedKeyAccess: false` on storage. ADF, Databricks (access connector) and Synapse use managed identities with RBAC role assignments. |
| Secrets | Key Vault with RBAC authorisation. The Synapse SQL admin password is generated at deploy time and stored in Key Vault. |
| PHI minimisation | Direct identifiers are dropped in silver, and gold contains only de-identified dimensions and aggregates. |
| Zone separation | Separate containers and Unity Catalog external locations for bronze, silver and gold. |
| Auditing | Storage and Key Vault diagnostics go to Log Analytics. KQL queries show who touched the PHI zones and flag any key or SAS access attempts. |
| CI/CD | GitHub OIDC federation (no stored credentials), least-privilege roles, and an approval gate before test. |
 
---
 
## Tech Stack
 
**Azure**: Data Factory · ADLS Gen2 · Databricks (Unity Catalog, Delta Lake, PySpark) · Synapse Analytics (serverless SQL) · Key Vault · Log Analytics / Azure Monitor · Entra ID · Cost Management  
**Tooling**: Bicep · GitHub Actions · PowerShell · Azure CLI · KQL · T-SQL · DAX · Power BI · Synthea
