# Databricks notebook source
# MAGIC %md
# MAGIC # 00 - Unity Catalog setup (run once, as a workspace admin)
# MAGIC Creates, idempotently:
# MAGIC * storage credential `hdp_lake_cred` (the Databricks access connector's managed identity)
# MAGIC * external locations `hdp_bronze`, `hdp_silver`, `hdp_gold`
# MAGIC * catalog `hdp` (managed storage in `silver/_uc_managed`) with schemas `silver`, `gold`, `ops`
# MAGIC
# MAGIC Fill both widgets from `outputs.json`: `storageAccountName` and `databricksAccessConnectorId`.

# COMMAND ----------
from databricks.sdk import WorkspaceClient
from databricks.sdk.service.catalog import AzureManagedIdentityRequest

dbutils.widgets.text("storage_account", "")
dbutils.widgets.text("access_connector_id", "")
acct = dbutils.widgets.get("storage_account")
connector = dbutils.widgets.get("access_connector_id")
assert acct and connector, "Fill both widgets from outputs.json"

w = WorkspaceClient()
existing = {c.name for c in w.storage_credentials.list()}
if "hdp_lake_cred" not in existing:
    w.storage_credentials.create(
        name="hdp_lake_cred",
        azure_managed_identity=AzureManagedIdentityRequest(access_connector_id=connector),
        comment="Databricks access connector for the HDP lake")
print("storage credential hdp_lake_cred ready")

# COMMAND ----------
comments = {"bronze": "Raw, immutable, PHI", "silver": "Cleaned, conformed, PHI",
            "gold": "Business-ready, de-identified aggregates"}
for zone, comment in comments.items():
    spark.sql(f"""CREATE EXTERNAL LOCATION IF NOT EXISTS hdp_{zone}
                  URL 'abfss://{zone}@{acct}.dfs.core.windows.net/'
                  WITH (STORAGE CREDENTIAL hdp_lake_cred) COMMENT '{comment}'""")

spark.sql(f"""CREATE CATALOG IF NOT EXISTS hdp
              MANAGED LOCATION 'abfss://silver@{acct}.dfs.core.windows.net/_uc_managed'
              COMMENT 'Healthcare Data Platform (training, synthetic data)'""")
for schema, comment in {"silver": "Conformed clinical and claims entities",
                        "gold": "Readmission star schema and aggregates",
                        "ops": "Data-quality results and run logs"}.items():
    spark.sql(f"CREATE SCHEMA IF NOT EXISTS hdp.{schema} COMMENT '{comment}'")

display(spark.sql("SHOW SCHEMAS IN hdp"))

# COMMAND ----------
# MAGIC %md
# MAGIC ### Least privilege (optional)
# MAGIC Create the groups in the account console first, then:
# MAGIC ```sql
# MAGIC GRANT USE CATALOG ON CATALOG hdp TO `hdp-analysts`;
# MAGIC GRANT USE SCHEMA, SELECT ON SCHEMA hdp.gold TO `hdp-analysts`;
# MAGIC GRANT ALL PRIVILEGES ON SCHEMA hdp.silver TO `hdp-engineers`;
# MAGIC ```
