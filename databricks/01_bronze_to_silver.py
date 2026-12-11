# Databricks notebook source
# MAGIC %md
# MAGIC # 01 - Bronze to Silver
# MAGIC Reads the latest (or a given) `ingest_date` partition of the Synthea CSVs in Bronze,
# MAGIC applies types, minimises PHI, runs data-quality rules, quarantines failures,
# MAGIC and MERGEs into external Delta tables in `hdp.silver`.

# COMMAND ----------
from pyspark.sql import functions as F, DataFrame
from delta.tables import DeltaTable

dbutils.widgets.text("storage_account", "")
dbutils.widgets.text("ingest_date", "")  # empty = latest partition
dbutils.widgets.text("catalog", "hdp")

acct = dbutils.widgets.get("storage_account")
catalog = dbutils.widgets.get("catalog")
assert acct, "Set the storage_account widget (see outputs.json)"

lake = lambda c: f"abfss://{c}@{acct}.dfs.core.windows.net"

# New tables without deletion vectors stay readable by Synapse serverless SQL (Lab 6)
spark.conf.set("spark.databricks.delta.properties.defaults.enableDeletionVectors", "false")


def latest_partition(source: str) -> str:
    parts = [p.name.rstrip("/").split("=")[1] for p in dbutils.fs.ls(f"{lake('bronze')}/{source}/")
             if p.name.startswith("ingest_date=")]
    return max(parts)


ingest_date = dbutils.widgets.get("ingest_date") or latest_partition("ehr_csv")
print(f"Processing ingest_date={ingest_date}")


def read_bronze(source: str, name: str) -> DataFrame:
    path = f"{lake('bronze')}/{source}/ingest_date={ingest_date}/{name}.csv"
    return (spark.read.option("header", True).option("multiLine", True).option("escape", '"').csv(path)
            .withColumn("_ingest_date", F.lit(ingest_date).cast("date"))
            .withColumn("_source_file", F.col("_metadata.file_path")))

# COMMAND ----------
# MAGIC %md ## Transform each entity

# COMMAND ----------
patients = (read_bronze("ehr_csv", "patients")
    .select(
        F.col("Id").alias("patient_id"),
        F.to_date("BIRTHDATE").alias("birth_date"),
        F.to_date("DEATHDATE").alias("death_date"),
        F.col("GENDER").alias("gender"),
        F.col("RACE").alias("race"),
        F.col("ETHNICITY").alias("ethnicity"),
        F.col("COUNTY").alias("county"),
        F.col("STATE").alias("state"),
        F.substring("ZIP", 1, 3).alias("zip3"),  # minimum necessary: 3-digit ZIP only
        "_ingest_date", "_source_file"))
# Dropped on purpose: SSN, DRIVERS, PASSPORT, names, street address, lat/lon.

encounters = (read_bronze("ehr_csv", "encounters")
    .select(
        F.col("Id").alias("encounter_id"),
        F.col("PATIENT").alias("patient_id"),
        F.col("ORGANIZATION").alias("organization_id"),
        F.col("PROVIDER").alias("provider_id"),
        F.col("PAYER").alias("payer_id"),
        F.lower("ENCOUNTERCLASS").alias("encounter_class"),
        F.to_timestamp("START").alias("start_ts"),
        F.to_timestamp("STOP").alias("stop_ts"),
        F.col("CODE").alias("snomed_code"),
        F.col("DESCRIPTION").alias("description"),
        F.col("REASONCODE").alias("reason_code"),
        F.col("REASONDESCRIPTION").alias("reason_description"),
        F.col("TOTAL_CLAIM_COST").cast("decimal(12,2)").alias("total_claim_cost"),
        F.col("PAYER_COVERAGE").cast("decimal(12,2)").alias("payer_coverage"),
        "_ingest_date", "_source_file"))

conditions = (read_bronze("ehr_csv", "conditions")
    .select(
        F.col("PATIENT").alias("patient_id"),
        F.col("ENCOUNTER").alias("encounter_id"),
        F.to_date("START").alias("onset_date"),
        F.to_date("STOP").alias("abatement_date"),
        F.col("CODE").alias("snomed_code"),
        F.col("DESCRIPTION").alias("description"),
        "_ingest_date", "_source_file")
    .withColumn("condition_key", F.sha2(F.concat_ws("|", "patient_id", "encounter_id", "snomed_code"), 256)))

organizations = (read_bronze("reference", "organizations")
    .select(F.col("Id").alias("organization_id"), F.col("NAME").alias("name"),
            F.col("CITY").alias("city"), F.col("STATE").alias("state"), "_ingest_date", "_source_file"))

payers = (read_bronze("reference", "payers")
    .select(F.col("Id").alias("payer_id"), F.col("NAME").alias("name"), "_ingest_date", "_source_file"))

# COMMAND ----------
# MAGIC %md ## Data-quality rules
# MAGIC Each rule is a SQL boolean expression. Rows failing any rule go to `_quarantine/<table>`.

# COMMAND ----------
dq_rules = {
    "patients":      {"pk_not_null": "patient_id IS NOT NULL",
                      "birth_not_future": "birth_date <= current_date()"},
    "encounters":    {"pk_not_null": "encounter_id IS NOT NULL",
                      "patient_not_null": "patient_id IS NOT NULL",
                      "stop_after_start": "stop_ts IS NULL OR stop_ts >= start_ts",
                      "cost_non_negative": "total_claim_cost IS NULL OR total_claim_cost >= 0"},
    "conditions":    {"patient_not_null": "patient_id IS NOT NULL",
                      "code_not_null": "snomed_code IS NOT NULL"},
    "organizations": {"pk_not_null": "organization_id IS NOT NULL"},
    "payers":        {"pk_not_null": "payer_id IS NOT NULL"},
}
keys = {"patients": "patient_id", "encounters": "encounter_id", "conditions": "condition_key",
        "organizations": "organization_id", "payers": "payer_id"}

spark.sql(f"""CREATE TABLE IF NOT EXISTS {catalog}.ops.dq_results (
    run_ts TIMESTAMP, ingest_date DATE, table_name STRING, rule STRING, failed_rows BIGINT, total_rows BIGINT)""")


def apply_dq(name: str, df: DataFrame) -> DataFrame:
    rules = dq_rules[name]
    df = df.cache()
    total = df.count()
    results, passed_expr = [], " AND ".join(f"coalesce({r}, false)" for r in rules.values())
    for rule, expr in rules.items():
        failed = df.filter(f"NOT coalesce({expr}, false)").count()
        results.append((rule, failed))
    (spark.createDataFrame([(r, f) for r, f in results], "rule string, failed_rows long")
        .select(F.current_timestamp().alias("run_ts"), F.lit(ingest_date).cast("date").alias("ingest_date"),
                F.lit(name).alias("table_name"), "rule", "failed_rows",
                F.lit(total).cast("long").alias("total_rows"))  # match the BIGINT column
        .write.mode("append").saveAsTable(f"{catalog}.ops.dq_results"))
    bad = df.filter(f"NOT ({passed_expr})")
    if bad.limit(1).count():
        bad.write.mode("append").format("delta").save(f"{lake('silver')}/_quarantine/{name}")
    print(f"{name}: {total} rows, failures {dict(results)}")
    return df.filter(passed_expr).dropDuplicates([keys[name]])

# COMMAND ----------
# MAGIC %md ## MERGE into Silver (idempotent: re-running a day changes nothing)

# COMMAND ----------
def upsert(name: str, df: DataFrame):
    table, path, key = f"{catalog}.silver.{name}", f"{lake('silver')}/{name}", keys[name]
    df = df.withColumn("_updated_ts", F.current_timestamp())
    if not spark.catalog.tableExists(table):
        df.write.format("delta").option("path", path).saveAsTable(table)
        return
    (DeltaTable.forName(spark, table).alias("t")
        .merge(df.alias("s"), f"t.{key} = s.{key}")
        .whenMatchedUpdateAll().whenNotMatchedInsertAll().execute())


for name, df in {"patients": patients, "encounters": encounters, "conditions": conditions,
                 "organizations": organizations, "payers": payers}.items():
    upsert(name, apply_dq(name, df))

display(spark.sql(f"SELECT * FROM {catalog}.ops.dq_results WHERE ingest_date = '{ingest_date}' ORDER BY table_name, rule"))
