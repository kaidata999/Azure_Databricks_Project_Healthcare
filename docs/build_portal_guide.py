"""Builds the portal build guide as HTML; Word (COM) then converts it to DOCX + PDF.
All code appendices are read from the tested project files, never retyped."""
import html, json, pathlib, sys

REPO = pathlib.Path(r"d:\Azure Automation\healthcare-data-platform")
OUT = pathlib.Path(sys.argv[1])

parts = []
def add(s): parts.append(s)
def esc(s): return html.escape(s, quote=False)
def h1(t): add(f"<h1>{t}</h1>")
def h2(t): add(f"<h2>{t}</h2>")
def h3(t): add(f"<h3>{t}</h3>")
def p(t): add(f"<p>{t}</p>")
def ul(items): add("<ul>" + "".join(f"<li>{i}</li>" for i in items) + "</ul>")
def ol(items): add("<ol>" + "".join(f"<li>{i}</li>" for i in items) + "</ol>")
def code(text): add(f"<pre>{esc(text.rstrip())}</pre>")
def codefile(rel): code((REPO / rel).read_text(encoding="utf-8"))
def table(head, rows, widths=None):
    w = widths or [100 // len(head)] * len(head)
    s = "<table class='t'><tr>" + "".join(f"<th width='{w[i]}%'>{h}</th>" for i, h in enumerate(head)) + "</tr>"
    for r in rows:
        s += "<tr>" + "".join(f"<td width='{w[i]}%'>{c}</td>" for i, c in enumerate(r)) + "</tr>"
    add(s + "</table>")
def note(kind, t):
    color = {"Important": "#FDECEA", "Tip": "#E8F4EA", "Cost": "#FFF6E0", "Check": "#E8F0FB"}[kind]
    add(f"<table class='n'><tr><td style='background:{color}'><b>{kind}:</b> {t}</td></tr></table>")
def checkpoint(t): note("Check", t)
def c(t): return f"<code>{esc(t)}</code>"
SOURCES_DEFAULT = c('["ehr_csv","ehr_fhir","claims","reference"]')
BAD_SOURCES = c('["does_not_exist"]')

# ---------------------------------------------------------------- front matter
add("<p class='title'>Healthcare Data Platform on Azure</p>")
add("<p class='subtitle'>Build it yourself in the Azure portal &mdash; consultant guide</p>")
add("<p class='meta'>Version 1.0 &middot; November 2026 &middot; Synthetic data only &middot; No scripts or AI tools required</p>")
p("This guide takes a consultant from an empty Azure subscription to a working, secured healthcare analytics platform: "
  "data lands in a data lake, Azure Data Factory ingests it, Azure Databricks cleans it and calculates 30-day hospital "
  "readmissions, Azure Synapse serves it, and Power BI shows it. Every resource is created by hand in the Azure portal, "
  "so you learn what each setting does. Budget 2&ndash;3 working days.")
add("<p>[[TOC]]</p>")
add("<br clear=all style='page-break-before:always'>")

# ---------------------------------------------------------------- 1 overview
h1("1. What you will build")
p("Contoso Health runs several hospitals and is penalised when patients are readmitted within 30 days of discharge. "
  "The platform answers four questions daily: the readmission rate per hospital and month, which conditions drive "
  "readmissions, what readmissions cost by payer, and which patient groups are high risk.")
table(["Layer", "Azure service", "What it does here"], [
    ["Storage", "ADLS Gen2 (storage account with hierarchical namespace)", "One data lake with five containers: landing, bronze, silver, gold, synapse"],
    ["Ingestion", "Azure Data Factory", "Copies each source folder from landing to bronze, partitioned by load date"],
    ["Transformation", "Azure Databricks + Unity Catalog", "Bronze &rarr; Silver (typed, de-duplicated, PHI minimised, data-quality checked) &rarr; Gold (readmission star schema)"],
    ["Serving", "Azure Synapse serverless SQL", "T-SQL views over the Gold Delta tables; no data copy, pay per query"],
    ["Reporting", "Power BI Desktop", "Readmission dashboard over the Synapse views"],
    ["Security", "Microsoft Entra ID, managed identities, Key Vault", "No passwords or storage keys anywhere"],
    ["Operations", "Log Analytics, Azure Monitor alerts, Cost Management budget", "Logs, failure email, spend alerts"],
], [16, 30, 54])
h3("Data flow")
ol(["Source files (patients, encounters, conditions, claims, reference data, FHIR bundles) are uploaded to the <b>landing</b> container.",
    "Data Factory copies them unchanged to <b>bronze/&lt;source&gt;/ingest_date=YYYY-MM-DD/</b>.",
    "Databricks notebook 01 reads the latest bronze partition and MERGEs cleaned tables into <b>silver</b>.",
    "Databricks notebook 02 builds the readmission tables in <b>gold</b>.",
    "Synapse views read gold; Power BI reads the views."])
h3("Health data rules for this build")
ul(["Use only the synthetic data pack supplied with this guide (generated with Synthea). Never load real patient data into a training subscription.",
    "Treat bronze and silver as PHI: restricted access, no direct identifiers in silver (names, SSN, addresses are dropped).",
    "Only gold is de-identified: patients appear only as a SHA-256 key.",
    "No storage account keys, SAS tokens or passwords: every service uses its managed identity and Azure RBAC."])

# ---------------------------------------------------------------- 2 prerequisites
h1("2. Before you start")
h2("2.1 Access and tools")
table(["You need", "Why"], [
    ["Owner on an Azure subscription (or Contributor + User Access Administrator on a resource group)", "You will create resources and assign roles"],
    ["A Microsoft Entra ID user in the same tenant", "Signs in to every service"],
    ["Power BI Desktop (free, Microsoft Store)", "Section 11"],
    ["Azure Storage Explorer (free, optional)", "Easiest way to upload the data pack folders"],
    ["HDP-Data-Pack.zip (59 MB) and HDP-Course-Kit.zip", "Synthetic input data, and the notebook files to import"],
], [55, 45])
h2("2.2 Naming")
p(f"Pick a short lowercase suffix, such as your initials (example: {c('ab')}). Names below use {c('<xx>')} for it. "
  "Storage accounts, Key Vaults, Data Factories and Synapse workspaces need globally unique names, so add two digits if a name is taken.")
table(["Resource", "Name"], [
    ["Resource group", "rg-hdp-dev-&lt;xx&gt;"],
    ["Storage account (lake)", "sthdpdev&lt;xx&gt;01 (lowercase letters and digits only)"],
    ["Key Vault", "kv-hdp-dev-&lt;xx&gt;01"],
    ["Log Analytics workspace", "log-hdp-dev-&lt;xx&gt;"],
    ["Data Factory", "adf-hdp-dev-&lt;xx&gt;01"],
    ["Databricks workspace", "dbw-hdp-dev-&lt;xx&gt;"],
    ["Databricks access connector", "dbac-hdp-dev-&lt;xx&gt;"],
    ["Synapse workspace", "syn-hdp-dev-&lt;xx&gt;01"],
    ["Action group", "ag-hdp-dev-&lt;xx&gt;"],
], [40, 60])
p("Apply these tags to every resource: workload = hdp, env = dev, owner = &lt;your email&gt;, costCenter = training, dataClass = phi-synthetic.")
h2("2.3 Check your subscription limits first (5 minutes)")
p("Two limits stopped the reference build. Check them before creating anything:")
ol([f"<b>Region allows Synapse.</b> Some subscriptions (for example Sponsorship offers) cannot create SQL servers in popular regions such as East US 2, East US and West Europe, and Synapse needs one. "
    "In the portal, open <b>Subscriptions &gt; your subscription &gt; Usage + quotas</b>, or simply try section 8 first in your chosen region. "
    f"In the reference build {c('eastus2')} was blocked and {c('centralus')} worked; {c('westus2')}, {c('westus3')}, {c('southcentralus')}, {c('centralindia')}, {c('southindia')} and {c('uksouth')} were also allowed. Synapse may sit in a different region from the lake.",
    f"<b>VM quota for the Databricks cluster.</b> Open <b>Subscriptions &gt; Usage + quotas</b>, filter by your region and search {c('DSv3')}. You need at least 4 free vCPUs in <b>Standard DSv3 Family</b>. "
    "In the reference build the DDSv5 family had a limit of 0, so the cluster uses Standard_D4s_v3."])
h2("2.4 Expected cost")
table(["Item", "Setting that keeps it cheap", "Approximate cost"], [
    ["Databricks cluster", "Single node, Standard_D4s_v3, auto-terminate 15 min", "About USD 0.6 per running hour; DBUs free during the 14-day trial"],
    ["Databricks NAT gateway", "Secure Cluster Connectivity (No Public IP) = No", "USD 0 (about USD 1/day if enabled)"],
    ["Synapse serverless SQL", "No dedicated SQL pool", "About USD 5 per TB scanned; this build scans MBs"],
    ["Data Factory", "Schedule trigger left stopped; run on demand", "Under USD 1"],
    ["Storage, Key Vault, alerts", "LRS, Hot tier", "Under USD 1"],
    ["Log Analytics", "Daily cap 0.1 GB", "USD 0&ndash;1"],
], [22, 48, 30])
note("Cost", "Prices are approximate list prices for US regions; check the Azure pricing calculator for yours. The only real risk is a Databricks cluster left running (about USD 15 a day). Always terminate it when you stop working.")

# ---------------------------------------------------------------- 3 foundation
h1("3. Foundation: resource group, budget, monitoring")
h2("3.1 Resource group")
ol(["Portal home &gt; <b>Resource groups</b> &gt; <b>Create</b>.",
    "Subscription: yours. Name: rg-hdp-dev-&lt;xx&gt;. Region: your lake region (for example East US 2).",
    "<b>Tags</b> tab: add the five tags from section 2.2. <b>Review + create</b> &gt; <b>Create</b>."])
h2("3.2 Budget")
ol(["Open the resource group &gt; <b>Cost Management &gt; Budgets</b> &gt; <b>Add</b>.",
    "Name: budget-hdp-dev-&lt;xx&gt;. Reset period: Monthly. Amount: 20 (your billing currency).",
    "<b>Alert conditions</b>: Actual 50%, Actual 80%, Forecasted 100%. Alert recipients: your email. <b>Create</b>."])
note("Tip", "Some subscription types (certain sponsorship or free offers) do not support budgets. If Budgets is greyed out, watch spend in Cost analysis instead.")
h2("3.3 Log Analytics workspace")
ol(["Search <b>Log Analytics workspaces</b> &gt; <b>Create</b>. Resource group: rg-hdp-dev-&lt;xx&gt;. Name: log-hdp-dev-&lt;xx&gt;. Same region. <b>Create</b>.",
    "Open it &gt; <b>Usage and estimated costs</b> &gt; <b>Daily cap</b> &gt; On, 0.1 GB/day. Retention stays at 30 days (free)."])
h2("3.4 Action group (who gets alert emails)")
ol(["Search <b>Monitor</b> &gt; <b>Alerts</b> &gt; <b>Action groups</b> &gt; <b>Create</b>.",
    "Resource group: rg-hdp-dev-&lt;xx&gt;. Name: ag-hdp-dev-&lt;xx&gt;. Display name: hdpalerts.",
    "<b>Notifications</b>: type Email/SMS/Push/Voice, name owner, tick Email and enter your address. <b>Review + create</b>."])

# ---------------------------------------------------------------- 4 lake
h1("4. Data lake (ADLS Gen2)")
h2("4.1 Create the storage account")
ol(["Search <b>Storage accounts</b> &gt; <b>Create</b>.",
    "<b>Basics</b>: resource group rg-hdp-dev-&lt;xx&gt;; name sthdpdev&lt;xx&gt;01; your region; Primary service: <i>Azure Blob Storage or Azure Data Lake Storage Gen2</i>; Performance: Standard; Redundancy: <b>LRS</b>.",
    "<b>Advanced</b>:<ul><li>Require secure transfer: <b>on</b></li><li>Allow enabling anonymous access on containers: <b>off</b></li>"
    "<li>Enable storage account key access: <b>off</b> (forces Entra ID for everything)</li><li>Default to Microsoft Entra authorization in the Azure portal: <b>on</b></li>"
    "<li>Minimum TLS version: <b>1.2</b></li><li>Enable hierarchical namespace: <b>on</b> (this is what makes it a data lake)</li><li>Access tier: Hot</li></ul>",
    "<b>Networking</b>: Enable public access from all networks (acceptable for training; section 12 covers private endpoints).",
    "<b>Data protection</b>: keep soft delete for blobs and containers, set both to 7 days.",
    "<b>Tags</b>: the five tags. <b>Review + create</b> &gt; <b>Create</b>."])
h2("4.2 Give yourself data access")
p("Because key access is off, even the subscription Owner cannot read or upload files until they hold a data role.")
ol(["Open the storage account &gt; <b>Access control (IAM)</b> &gt; <b>Add &gt; Add role assignment</b>.",
    "Role: <b>Storage Blob Data Contributor</b> &gt; Next. Assign access to: User, group, or service principal &gt; <b>Select members</b>: yourself.",
    "<b>Review + assign</b>. Role assignments can take up to 5 minutes to apply."])
h2("4.3 Create the containers")
ol(["Storage account &gt; <b>Data storage &gt; Containers</b> &gt; <b>+ Container</b>.",
    f"Create five containers, each with anonymous access level Private: {c('landing')}, {c('bronze')}, {c('silver')}, {c('gold')}, {c('synapse')}."])
table(["Container", "Holds", "Contains PHI?"], [
    ["landing", "Files exactly as dropped by source systems", "Yes"],
    ["bronze", "Immutable copies by load date: &lt;source&gt;/ingest_date=YYYY-MM-DD/", "Yes"],
    ["silver", "Cleaned Delta tables, quarantine, Unity Catalog managed storage", "Yes (minimised)"],
    ["gold", "Readmission star schema (Delta)", "No (de-identified)"],
    ["synapse", "Synapse workspace system files", "No"],
], [18, 62, 20])
h2("4.4 Send storage logs to Log Analytics")
ol(["Storage account &gt; <b>Monitoring &gt; Diagnostic settings</b> &gt; select <b>blob</b> &gt; <b>Add diagnostic setting</b>.",
    "Name: diag-to-law. Tick <b>StorageRead</b>, <b>StorageWrite</b>, <b>StorageDelete</b> and metric <b>Transaction</b>. Destination: Send to Log Analytics workspace &gt; log-hdp-dev-&lt;xx&gt;. <b>Save</b>."])
checkpoint("Storage account &gt; Settings &gt; Configuration shows <b>Allow storage account key access: Disabled</b>; Overview shows <b>Hierarchical namespace: Enabled</b>; five containers exist.")

# ---------------------------------------------------------------- 5 key vault
h1("5. Key Vault")
ol(["Search <b>Key vaults</b> &gt; <b>Create</b>. Resource group rg-hdp-dev-&lt;xx&gt;; name kv-hdp-dev-&lt;xx&gt;01; region; pricing tier Standard.",
    "Days to retain deleted vaults: <b>7</b>. Purge protection: <b>Disable</b> (training only; enable in production).",
    "<b>Access configuration</b>: Permission model <b>Azure role-based access control</b> (not access policies).",
    "<b>Create</b>. Then Key Vault &gt; <b>Access control (IAM)</b> &gt; add role <b>Key Vault Secrets Officer</b> for yourself.",
    f"<b>Objects &gt; Secrets &gt; Generate/Import</b>: name {c('lake-storage-account-name')}, value sthdpdev&lt;xx&gt;01.",
    "<b>Diagnostic settings</b> &gt; Add: category group <b>audit</b> &gt; Log Analytics workspace log-hdp-dev-&lt;xx&gt;."])
note("Tip", "Nothing in this build strictly needs a secret, because managed identities replace them. The vault is here so that real source systems (an SFTP password, an API key) have a safe home, and so you practise the RBAC model.")

# ---------------------------------------------------------------- 6 adf
h1("6. Ingestion with Azure Data Factory")
h2("6.1 Create the factory and grant it lake access")
ol(["Search <b>Data factories</b> &gt; <b>Create</b>. Resource group, name adf-hdp-dev-&lt;xx&gt;01, region, version V2.",
    "<b>Git configuration</b>: tick <i>Configure Git later</i>. Leave the system-assigned managed identity on. <b>Create</b>.",
    "Storage account &gt; <b>Access control (IAM)</b> &gt; Add role assignment &gt; <b>Storage Blob Data Contributor</b> &gt; Assign access to: <b>Managed identity</b> &gt; Select members &gt; Managed identity: <b>Data factory (V2)</b> &gt; adf-hdp-dev-&lt;xx&gt;01.",
    "Key Vault &gt; Access control (IAM) &gt; role <b>Key Vault Secrets User</b> &gt; Managed identity &gt; the same factory.",
    "Data factory &gt; <b>Diagnostic settings</b> &gt; Add: <b>allLogs</b> and <b>AllMetrics</b> &gt; Log Analytics workspace &gt; Destination table: <b>Resource specific</b>."])
h2("6.2 Upload the data to landing")
p("Unzip HDP-Data-Pack.zip. It contains data/landing/ with four folders: ehr_csv (6 files), claims (1), reference (3) and ehr_fhir (100). Upload each folder into the <b>landing</b> container keeping the folder names.")
ul(["<b>Azure Storage Explorer (recommended):</b> sign in with your Azure account &gt; your storage account &gt; Blob Containers &gt; landing &gt; <b>Upload &gt; Upload Folder</b> for each of the four folders.",
    "<b>Portal:</b> storage account &gt; <b>Storage browser</b> &gt; Blob containers &gt; landing &gt; <b>Add Directory</b> (for example ehr_csv) &gt; open it &gt; <b>Upload</b> and select the files. Check that <i>Authentication method</i> shows <b>Microsoft Entra user account</b>."])
note("Important", "An <i>AuthorizationPermissionMismatch</i> or 403 error means section 4.2 is missing or has not applied yet. Wait 5 minutes and sign out and back in.")
h2("6.3 Linked service, dataset and pipeline (ADF Studio)")
p("Data factory &gt; <b>Launch studio</b>.")
h3("Linked service to the lake")
ol(["<b>Manage</b> (toolbox icon) &gt; <b>Linked services</b> &gt; <b>New</b> &gt; <b>Azure Data Lake Storage Gen2</b>.",
    "Name: ls_adls_lake. Authentication type: <b>System Assigned Managed Identity</b>. Account selection: From Azure subscription &gt; your storage account.",
    "<b>Test connection</b> (must succeed without any key) &gt; <b>Create</b>."])
h3("Parameterised binary dataset")
ol(["<b>Author</b> (pencil) &gt; <b>+</b> &gt; <b>Dataset</b> &gt; Azure Data Lake Storage Gen2 &gt; format <b>Binary</b>. Name ds_adls_binary; linked service ls_adls_lake; leave the path empty &gt; OK.",
    f"<b>Parameters</b> tab: add {c('container')} (String) and {c('folder')} (String).",
    f"<b>Connection</b> tab &gt; File path: File system = <i>Add dynamic content</i> {c('@dataset().container')}; Directory = {c('@dataset().folder')}; File name empty."])
h3("Pipeline")
ol(["Author &gt; <b>+</b> &gt; <b>Pipeline</b>. Name: pl_ingest_landing_to_bronze.",
    f"Click the empty canvas &gt; <b>Parameters</b>: {c('sources')} type Array, default {SOURCES_DEFAULT}; {c('ingestDate')} type String, default empty.",
    f"Drag a <b>ForEach</b> activity (name ForEachSource). Settings: Sequential <b>off</b>, Batch count 4, Items {c('@pipeline().parameters.sources')}.",
    "Open the ForEach (pencil) and drag in a <b>Copy data</b> activity named CopyLandingToBronze. General: Retry 2, Retry interval 60.",
    f"<b>Source</b>: dataset ds_adls_binary; container {c('landing')}; folder {c('@item()')}; File path type: <b>File path in dataset</b>; tick <b>Recursively</b>.",
    "<b>Sink</b>: dataset ds_adls_binary; container " + c("bronze") + "; folder (dynamic content):"
    + "<pre>" + esc("@concat(item(), '/ingest_date=', if(empty(pipeline().parameters.ingestDate), formatDateTime(pipeline().TriggerTime, 'yyyy-MM-dd'), pipeline().parameters.ingestDate))") + "</pre>Copy behavior: <b>Preserve hierarchy</b>.",
    "<b>Validate</b> &gt; <b>Publish all</b>."])
note("Tip", "Appendix A has the full pipeline JSON. In ADF Studio you can open the pipeline's <b>{ }</b> code view and compare, or paste it to recreate the pipeline.")
h3("Run it")
ol(["Pipeline &gt; <b>Debug</b> with default parameters. Four copy runs appear in the Output tab and finish in about a minute.",
    "<b>Add trigger &gt; New/Edit &gt; New</b>: name tr_daily_0200, Schedule, every 1 day at 02:00 UTC. Leave it <b>stopped</b> for training (start it only to demonstrate scheduling) &gt; Publish all."])
checkpoint("Storage browser shows bronze/ehr_csv/ingest_date=&lt;today&gt;/ with 6 CSV files, plus the same structure for claims, reference and ehr_fhir. Total 110 files in bronze.")

# ---------------------------------------------------------------- 7 databricks
h1("7. Transformation with Azure Databricks")
h2("7.1 Workspace and access connector")
ol(["Search <b>Azure Databricks</b> &gt; <b>Create</b>. Resource group; workspace name dbw-hdp-dev-&lt;xx&gt;; region (same as the lake); Pricing tier <b>Trial (Premium &ndash; 14 days free DBUs)</b>, or Premium if your trial is used. Managed resource group name: rg-hdp-dev-&lt;xx&gt;-dbx-managed.",
    "<b>Networking</b>: Deploy with Secure Cluster Connectivity (No Public IP): <b>No</b> (avoids an always-on NAT gateway; use Yes with VNet injection in production). Deploy in your own VNet: No. <b>Create</b> (about 5 minutes).",
    "Search <b>Access Connector for Azure Databricks</b> &gt; <b>Create</b>: name dbac-hdp-dev-&lt;xx&gt;, same region, system-assigned identity on. Copy its <b>Resource ID</b> from Overview &gt; JSON View.",
    "Storage account &gt; Access control (IAM) &gt; <b>Storage Blob Data Contributor</b> &gt; Managed identity &gt; <b>Access Connector for Azure Databricks</b> &gt; dbac-hdp-dev-&lt;xx&gt;."])
note("Tip", "New workspaces are automatically attached to a regional Unity Catalog metastore. In the workspace, Catalog should list a catalog named after the workspace. If it does not, an account admin must enable Unity Catalog first.")
h2("7.2 Cluster")
ol(["Workspace &gt; <b>Compute</b> &gt; <b>Create compute</b>.",
    "Name hdp-demo-single-node. Policy: Unrestricted. <b>Single node</b>. Access mode: <b>Dedicated (single user)</b>, yourself.",
    "Databricks runtime: <b>16.4 LTS</b> (Scala 2.12). Node type: <b>Standard_D4s_v3</b>. Terminate after <b>15</b> minutes of inactivity.",
    f"<b>Advanced &gt; Spark config</b>: {c('spark.databricks.delta.properties.defaults.enableDeletionVectors false')} (Synapse cannot read Delta tables with deletion vectors). <b>Create</b>; it takes about 7 minutes to start."])
h2("7.3 Unity Catalog: credential, locations, catalog")
p("Do the credential and locations in the UI once to learn the model; notebook 00 then makes the catalog and schemas (and would create anything missing).")
ol(["<b>Catalog</b> &gt; gear icon or <b>External data</b> &gt; <b>Credentials</b> &gt; <b>Create credential</b>: type Azure Managed Identity; name <b>hdp_lake_cred</b>; Access connector ID: the resource ID from 7.1.",
    "<b>External data &gt; External locations &gt; Create location</b>, three times, credential hdp_lake_cred:"
    "<ul><li>hdp_bronze &mdash; abfss://bronze@sthdpdev&lt;xx&gt;01.dfs.core.windows.net/</li><li>hdp_silver &mdash; abfss://silver@sthdpdev&lt;xx&gt;01.dfs.core.windows.net/</li><li>hdp_gold &mdash; abfss://gold@sthdpdev&lt;xx&gt;01.dfs.core.windows.net/</li></ul>Click <b>Test connection</b> on each.",
    "<b>Workspace</b> &gt; your folder (or Shared) &gt; create folder hdp &gt; <b>Import</b> the three notebooks from HDP-Course-Kit.zip (databricks/00_setup_unity_catalog.py, 01_bronze_to_silver.py, 02_silver_to_gold.py). Alternatively create a Python notebook and paste the code from Appendix B.",
    f"Open <b>00_setup_unity_catalog</b>, attach the cluster, fill widgets {c('storage_account')} = sthdpdev&lt;xx&gt;01 and {c('access_connector_id')} = the resource ID &gt; <b>Run all</b>. It creates catalog {c('hdp')} (managed storage in silver/_uc_managed) and schemas silver, gold, ops."])
h2("7.4 Bronze to Silver, Silver to Gold")
ol([f"Open <b>01_bronze_to_silver</b>, set widget {c('storage_account')} &gt; Run all (about 1&ndash;2 minutes). The last cell shows data-quality results: every rule should report 0 failures.",
    f"Open <b>02_silver_to_gold</b>, set {c('storage_account')} &gt; Run all (under 1 minute). The last cell shows the readmission rate by condition family.",
    "Run 01 again for the same day: row counts must not change (MERGE makes the load idempotent)."])
table(["Notebook", "Reads", "Writes", "Key logic"], [
    ["01_bronze_to_silver", "bronze CSVs, latest ingest_date", "hdp.silver.patients, encounters, conditions, organizations, payers; hdp.ops.dq_results; silver/_quarantine", "Typing, drop SSN/names/address, ZIP to 3 digits, 10 data-quality rules, MERGE on business keys"],
    ["02_silver_to_gold", "hdp.silver.*", "hdp.gold.dim_hospital, dim_payer, dim_patient, fact_inpatient_stay, agg_readmission_monthly", "Next inpatient admission within 0&ndash;30 days of discharge (window function), deaths excluded, SHA-256 patient key"],
], [18, 20, 32, 30])
h2("7.5 Make it a job")
ol(["<b>Jobs &amp; Pipelines</b> (or Workflows) &gt; <b>Create job</b>, name hdp-medallion.",
    "Task 1: bronze_to_silver, type Notebook, path 01_bronze_to_silver, compute: the existing cluster.",
    "Task 2: silver_to_gold, notebook 02_silver_to_gold, depends on bronze_to_silver.",
    f"Job parameters: {c('storage_account')} = sthdpdev&lt;xx&gt;01 and {c('catalog')} = hdp. <b>Run now</b> and watch both tasks turn green."])
checkpoint("Catalog &gt; hdp &gt; gold shows five tables; hdp.gold.agg_readmission_monthly has 769 rows. Terminate the cluster when you finish (Compute &gt; Terminate).")

# ---------------------------------------------------------------- 8 synapse
h1("8. Serving with Azure Synapse (serverless SQL)")
ol(["Search <b>Azure Synapse Analytics</b> &gt; <b>Create</b>. Resource group; workspace name syn-hdp-dev-&lt;xx&gt;01; region: one that allows SQL provisioning (section 2.3).",
    "Select Data Lake Storage Gen2: From subscription &gt; account sthdpdev&lt;xx&gt;01 &gt; File system <b>synapse</b>. Tick <b>Assign myself the Storage Blob Data Contributor role</b>.",
    "<b>Security</b>: Authentication method <b>Use only Microsoft Entra ID authentication</b>.",
    "<b>Networking</b>: tick <i>Allow connections from all IP addresses</i> only for a short training; otherwise leave it and add your IP in step 5. <b>Create</b> (about 5 minutes).",
    "Synapse workspace &gt; <b>Security &gt; Networking</b> &gt; <b>Add client IP</b> &gt; Save. Repeat whenever your public IP changes.",
    "Storage account &gt; IAM &gt; <b>Storage Blob Data Contributor</b> &gt; Managed identity &gt; Synapse workspace &gt; syn-hdp-dev-&lt;xx&gt;01.",
    "Synapse workspace &gt; <b>Open Synapse Studio</b> &gt; <b>Develop</b> &gt; <b>+ SQL script</b>. Connect to: <b>Built-in</b>.",
    "Paste Appendix C, replace &lt;storage_account&gt; with sthdpdev&lt;xx&gt;01 and run it section by section (select the lines between GO markers and click Run). It creates database hdp_serving, schema rpt and five views, then runs two smoke tests."])
note("Important", "Serverless SQL reads the lake with <i>your</i> Entra identity, so you (and later every report user) need Storage Blob Data Reader or Contributor on the storage account.")
checkpoint("The cross-check query in Appendix C returns 853 index stays, 108 readmissions and 12.7% &mdash; exactly the Databricks result.")

# ---------------------------------------------------------------- 9 power bi
h1("9. Power BI dashboard")
ol(["Power BI Desktop &gt; <b>Get data</b> &gt; <b>Azure Synapse Analytics SQL</b>.",
    "Server: syn-hdp-dev-&lt;xx&gt;01-ondemand.sql.azuresynapse.net (Synapse workspace Overview &gt; <b>Serverless SQL endpoint</b>). Database: hdp_serving. Data connectivity mode: <b>DirectQuery</b>.",
    "Sign in with <b>Microsoft account</b> (your Entra ID). Select rpt.agg_readmission_monthly &gt; Load.",
    "Modeling &gt; <b>New measure</b>: paste each measure from Appendix E.",
    "Build one page: cards for Index Stays, Readmission Rate (Percentage, 1 decimal) and Total Cost; line chart of Readmission Rate by discharge_month; bar chart by condition_family; table by hospital_name; slicer on payer_name.",
    "Save as HDP-Readmissions.pbix. Publish only if you have a Pro or PPU licence."])
checkpoint("Cards show 853 index stays, 108 readmissions and 12.7%; coronary disease is the highest condition family at 27.7%.")

# ---------------------------------------------------------------- 10 monitoring
h1("10. Monitoring and alerting")
h2("10.1 Pipeline failure alert")
ol(["Data factory &gt; <b>Monitoring &gt; Alerts</b> &gt; <b>Create &gt; Alert rule</b>.",
    "Condition: signal <b>Failed pipeline runs metrics</b>; aggregation Total; operator Greater than; threshold 0; check every 5 minutes; lookback 15 minutes.",
    "Actions: select action group ag-hdp-dev-&lt;xx&gt;. Details: severity 2, name alert-adf-failed-runs. <b>Create</b>.",
    f"Test it: in ADF Studio debug the pipeline with {c('sources')} = {BAD_SOURCES}. It fails with PathNotFound; the email arrived 9 minutes after the failure in the reference build."])
h2("10.2 Log queries")
p("Log Analytics workspace &gt; <b>Logs</b> &gt; paste each query from Appendix D. Expect: your pipeline runs; failed activities; only the Data Factory identity (OAuth) and Unity Catalog (DelegationSAS, a short-lived token derived from its managed identity) touching bronze/silver; <b>zero</b> rows for account-key or SAS access. New logs take 5&ndash;15 minutes to appear.")
note("Tip", "Pin queries 1 and 3 to a dashboard named HDP Operations.")

# ---------------------------------------------------------------- 11 validation
h1("11. Validation answer key")
p("With HDP-Data-Pack.zip every consultant must get exactly these results.")
table(["Check", "Expected"], [
    ["Files in landing and in bronze", "110 each (6 ehr_csv, 1 claims, 3 reference, 100 ehr_fhir)"],
    ["hdp.silver.patients / encounters / conditions", "1,125 / 65,946 / 39,585"],
    ["hdp.silver.organizations / payers", "815 / 10"],
    ["hdp.gold.fact_inpatient_stay", "866 rows"],
    ["hdp.gold.agg_readmission_monthly", "769 rows"],
    ["Data-quality rules evaluated / failing", "10 / 0"],
    ["Index stays / 30-day readmissions / rate", "853 / 108 / 12.7%"],
    ["Highest condition family", "Coronary disease 27.7% (33 of 119)"],
    ["Stays in family 'Other'", "702 of 853 (82%) &mdash; improvement target"],
    ["Synapse cross-check", "Identical totals to Databricks"],
    ["Account-key or SAS access in StorageBlobLogs", "0 rows"],
], [50, 50])

# ---------------------------------------------------------------- 12 production
h1("12. Taking it to production")
p("The build above is secure by identity but open on the network, to keep it simple and cheap. For a real hospital workload add:")
ul(["Private endpoints for storage (blob and dfs), Key Vault and Synapse; set public network access to Disabled.",
    "Databricks with VNet injection and Secure Cluster Connectivity; a NAT gateway or firewall for egress.",
    "Entra groups (for example grp-hdp-phi-readers) instead of user role assignments; Privileged Identity Management for admin roles.",
    "Key Vault purge protection, 90-day soft delete, and customer-managed keys for storage.",
    "Azure Policy: assign the HIPAA HITRUST built-in initiative to the subscription.",
    "Microsoft Purview to scan silver and gold and label sensitive columns.",
    "A Business Associate Agreement with Microsoft before any real PHI is stored.",
    "Infrastructure as code (Bicep) and CI/CD (GitHub Actions or Azure DevOps) instead of portal clicks; the course kit contains a reference template."])

# ---------------------------------------------------------------- 13 troubleshooting
h1("13. Troubleshooting (all seen in the reference build)")
table(["Symptom", "Cause", "Fix"], [
    ["Synapse deployment fails: SqlServerRegionDoesNotAllowProvisioning", "Subscription cannot create SQL servers in that region", "Create Synapse in another region (centralus worked); the lake can stay where it is"],
    ["Cluster creation fails with a quota error", "0 vCPU quota for the chosen VM family (DDSv5 in the reference build)", "Use Standard_D4s_v3, or request a quota increase in Usage + quotas"],
    ["403 / AuthorizationPermissionMismatch uploading or browsing files", "Key access is off and you have no data role", "Section 4.2; wait 5 minutes"],
    ["Databricks PERMISSION_DENIED on abfss:// paths", "Access connector lacks a role, or external location missing", "Section 7.1 step 4 and 7.3; Test connection on each location"],
    ["Notebook 01: DELTA_FAILED_TO_MERGE_FIELDS on total_rows", "Older notebook version wrote an int into a BIGINT column", "Use the notebook in Appendix B (casts to long)"],
    ["Synapse: Delta reader version / deletion vectors not supported", "Gold tables created with deletion vectors", "Spark config in 7.2; drop and re-create the gold tables by re-running notebook 02"],
    ["Synapse login times out", "Your IP is not in the firewall", "Section 8 step 5"],
    ["Alert email not received", "Takes 9&ndash;15 minutes; may land in spam", "Monitor &gt; Alerts shows Fired state"],
    ["Budget page unavailable", "Subscription offer does not support budgets", "Use Cost analysis and the daily Log Analytics cap"],
], [32, 32, 36])

# ---------------------------------------------------------------- 14 teardown
h1("14. Teardown")
ol(["Databricks: terminate the cluster.",
    "Data Factory: stop the trigger if you started it.",
    "Resource groups &gt; rg-hdp-dev-&lt;xx&gt; &gt; <b>Delete resource group</b>. The Databricks and Synapse managed resource groups are removed with their workspaces.",
    "Key Vault stays soft-deleted for 7 days; purge it under Key vaults &gt; Manage deleted vaults if you need the name again.",
    "Next day, check Cost analysis shows no new spend."])

# ---------------------------------------------------------------- appendices
add("<br clear=all style='page-break-before:always'>")
h1("Appendix A. Data Factory pipeline JSON")
pipeline = {"name": "pl_ingest_landing_to_bronze", "properties": {
    "description": "Copies each source folder in landing to bronze/<source>/ingest_date=<yyyy-MM-dd>/ unchanged.",
    "parameters": {"sources": {"type": "array", "defaultValue": ["ehr_csv", "ehr_fhir", "claims", "reference"]},
                   "ingestDate": {"type": "string", "defaultValue": ""}},
    "activities": [{"name": "ForEachSource", "type": "ForEach", "typeProperties": {
        "items": {"value": "@pipeline().parameters.sources", "type": "Expression"},
        "isSequential": False, "batchCount": 4,
        "activities": [{"name": "CopyLandingToBronze", "type": "Copy",
            "policy": {"timeout": "0.02:00:00", "retry": 2, "retryIntervalInSeconds": 60},
            "inputs": [{"referenceName": "ds_adls_binary", "type": "DatasetReference",
                        "parameters": {"container": "landing", "folder": {"value": "@item()", "type": "Expression"}}}],
            "outputs": [{"referenceName": "ds_adls_binary", "type": "DatasetReference",
                         "parameters": {"container": "bronze", "folder": {"value": "@concat(item(), '/ingest_date=', if(empty(pipeline().parameters.ingestDate), formatDateTime(pipeline().TriggerTime, 'yyyy-MM-dd'), pipeline().parameters.ingestDate))", "type": "Expression"}}}],
            "typeProperties": {"source": {"type": "BinarySource", "storeSettings": {"type": "AzureBlobFSReadSettings", "recursive": True}},
                               "sink": {"type": "BinarySink", "storeSettings": {"type": "AzureBlobFSWriteSettings", "copyBehavior": "PreserveHierarchy"}}}}]}}]}}
code(json.dumps(pipeline, indent=2))
h2("Dataset ds_adls_binary")
code(json.dumps({"name": "ds_adls_binary", "properties": {"type": "Binary",
    "linkedServiceName": {"referenceName": "ls_adls_lake", "type": "LinkedServiceReference"},
    "parameters": {"container": {"type": "string"}, "folder": {"type": "string"}},
    "typeProperties": {"location": {"type": "AzureBlobFSLocation",
        "fileSystem": {"value": "@dataset().container", "type": "Expression"},
        "folderPath": {"value": "@dataset().folder", "type": "Expression"}}}}}, indent=2))

h1("Appendix B. Databricks notebooks")
p("Identical to the files in HDP-Course-Kit.zip (databricks/). Lines starting with # COMMAND ---------- separate cells; # MAGIC lines are Markdown cells. "
  "Where a comment says <i>from outputs.json</i> (a file produced by the scripted version of this build), use your own values instead: "
  "the storage account name, and the access connector's resource ID.")
h2("B.1 00_setup_unity_catalog.py"); codefile("databricks/00_setup_unity_catalog.py")
h2("B.2 01_bronze_to_silver.py"); codefile("databricks/01_bronze_to_silver.py")
h2("B.3 02_silver_to_gold.py"); codefile("databricks/02_silver_to_gold.py")

h1("Appendix C. Synapse serverless SQL")
codefile("sql/synapse_serverless_gold_views.sql")
h2("Cross-check query")
codefile("sql/demo_check.sql")

h1("Appendix D. Log Analytics (KQL) queries")
codefile("monitoring/queries.kql")

h1("Appendix E. Power BI measures (DAX)")
codefile("powerbi/measures.dax")

css = """
body { font-family: Calibri, Arial, sans-serif; font-size: 11pt; color: #1F1F1F; }
p.title { font-size: 26pt; font-weight: bold; color: #0B3D66; margin-top: 120pt; margin-bottom: 6pt; }
p.subtitle { font-size: 15pt; color: #2E6DA4; margin-bottom: 18pt; }
p.meta { font-size: 10pt; color: #666666; margin-bottom: 24pt; }
h1 { font-size: 17pt; color: #0B3D66; margin-top: 18pt; margin-bottom: 6pt; page-break-after: avoid; }
h2 { font-size: 13.5pt; color: #2E6DA4; margin-top: 14pt; margin-bottom: 4pt; page-break-after: avoid; }
h3 { font-size: 11.5pt; color: #1F1F1F; margin-top: 10pt; margin-bottom: 3pt; page-break-after: avoid; }
p { margin-top: 3pt; margin-bottom: 6pt; line-height: 115%; }
li { margin-bottom: 4pt; line-height: 115%; }
table.t { border-collapse: collapse; width: 100%; margin: 4pt 0 10pt 0; }
table.t th { background: #DCE8F4; border: 1px solid #9FB7CF; padding: 4pt; text-align: left; font-size: 10pt; }
table.t td { border: 1px solid #C9D6E3; padding: 4pt; vertical-align: top; font-size: 10pt; }
table.n { border-collapse: collapse; width: 100%; margin: 6pt 0 10pt 0; }
table.n td { border: none; padding: 6pt; font-size: 10pt; }
pre { font-family: Consolas, 'Courier New', monospace; font-size: 8pt; background: #F3F3F3; padding: 4pt; margin: 4pt 0 8pt 0; white-space: pre-wrap; }
code { font-family: Consolas, 'Courier New', monospace; font-size: 9.5pt; color: #8A1538; }
"""
OUT.write_text("<html><head><meta charset='utf-8'><title>Healthcare Data Platform on Azure - Portal Build Guide</title>"
               f"<style>{css}</style></head><body>" + "\n".join(parts) + "</body></html>", encoding="utf-8")
print(f"wrote {OUT} ({OUT.stat().st_size:,} bytes, {len(parts)} blocks)")
