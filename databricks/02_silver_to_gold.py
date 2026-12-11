# Databricks notebook source
# MAGIC %md
# MAGIC # 02 - Silver to Gold: 30-day readmission star schema
# MAGIC * `dim_hospital`, `dim_payer`, `dim_patient` (age band, chronic-condition count; no direct identifiers)
# MAGIC * `fact_inpatient_stay` - one row per inpatient stay with readmission flag
# MAGIC * `agg_readmission_monthly` - de-identified aggregate for BI
# MAGIC
# MAGIC **Readmission rule (simplified CMS-style):** an inpatient stay is a readmission index if the same
# MAGIC patient has another inpatient admission 0-30 days after discharge. Stays ending in death are excluded as index stays.

# COMMAND ----------
from pyspark.sql import functions as F, Window

dbutils.widgets.text("storage_account", "")
dbutils.widgets.text("catalog", "hdp")
acct, catalog = dbutils.widgets.get("storage_account"), dbutils.widgets.get("catalog")
assert acct, "Set the storage_account widget"
gold_path = lambda t: f"abfss://gold@{acct}.dfs.core.windows.net/{t}"
S = lambda t: spark.table(f"{catalog}.silver.{t}")

# Synapse serverless (Lab 6) cannot read Delta tables that use deletion vectors
spark.conf.set("spark.databricks.delta.properties.defaults.enableDeletionVectors", "false")


def write_gold(df, name):
    (df.write.format("delta").mode("overwrite").option("overwriteSchema", "true")
       .option("path", gold_path(name))
       .saveAsTable(f"{catalog}.gold.{name}"))
    print(f"{name}: {spark.table(f'{catalog}.gold.{name}').count()} rows")

# COMMAND ----------
# Condition families by description (Synthea uses SNOMED CT)
condition_family = (F.when(F.lower("text").rlike("heart failure"), "Heart failure")
    .when(F.lower("text").rlike("chronic obstructive|copd|emphysema|chronic bronchitis"), "COPD")
    .when(F.lower("text").rlike("pneumonia"), "Pneumonia")
    .when(F.lower("text").rlike("diabetes"), "Diabetes")
    .when(F.lower("text").rlike("myocardial infarction|coronary"), "Coronary disease")
    .when(F.lower("text").rlike("chronic kidney"), "Chronic kidney disease")
    .otherwise("Other"))

# COMMAND ----------
# Dimensions
write_gold(S("organizations").select(F.col("organization_id").alias("hospital_id"),
                                     F.col("name").alias("hospital_name"), "city", "state"), "dim_hospital")
write_gold(S("payers").select("payer_id", F.col("name").alias("payer_name")), "dim_payer")

chronic = (S("conditions").withColumn("text", F.col("description"))
           .withColumn("family", condition_family).filter("family <> 'Other'")
           .groupBy("patient_id").agg(F.countDistinct("family").alias("chronic_condition_count")))

dim_patient = (S("patients").join(chronic, "patient_id", "left")
    .withColumn("age", F.floor(F.months_between(F.coalesce("death_date", F.current_date()), "birth_date") / 12))
    .withColumn("age_band", F.when(F.col("age") < 18, "0-17").when(F.col("age") < 45, "18-44")
                .when(F.col("age") < 65, "45-64").when(F.col("age") < 80, "65-79").otherwise("80+"))
    .select(F.sha2("patient_id", 256).alias("patient_key"),  # pseudonymous key for Gold
            "gender", "race", "ethnicity", "state", "age_band",
            F.coalesce("chronic_condition_count", F.lit(0)).alias("chronic_condition_count")))
write_gold(dim_patient, "dim_patient")

# COMMAND ----------
# Fact: inpatient stays with 30-day readmission flag
w = Window.partitionBy("patient_id").orderBy("start_ts")
stays = (S("encounters").filter("encounter_class = 'inpatient' AND stop_ts IS NOT NULL")
    .join(S("patients").select("patient_id", "death_date"), "patient_id", "left")
    .withColumn("next_admit_ts", F.lead("start_ts").over(w))
    .withColumn("days_to_readmit", F.datediff("next_admit_ts", "stop_ts"))
    .withColumn("died_in_stay", F.col("death_date").isNotNull() & (F.col("death_date") <= F.to_date("stop_ts")))
    .withColumn("is_index_stay", ~F.col("died_in_stay"))
    .withColumn("readmit_30d", F.col("is_index_stay") & F.col("days_to_readmit").between(0, 30))
    .withColumn("text", F.coalesce("reason_description", "description"))
    .withColumn("condition_family", condition_family)
    .select(
        "encounter_id",
        F.sha2("patient_id", 256).alias("patient_key"),
        F.col("organization_id").alias("hospital_id"),
        "payer_id",
        F.to_date("start_ts").alias("admit_date"),
        F.to_date("stop_ts").alias("discharge_date"),
        F.date_trunc("month", "stop_ts").cast("date").alias("discharge_month"),
        (F.datediff("stop_ts", "start_ts")).alias("length_of_stay_days"),
        "condition_family", "total_claim_cost", "payer_coverage",
        "is_index_stay", F.coalesce("readmit_30d", F.lit(False)).alias("readmit_30d"), "days_to_readmit"))
write_gold(stays, "fact_inpatient_stay")

# COMMAND ----------
# Aggregate for BI (no patient-level rows)
agg = (spark.table(f"{catalog}.gold.fact_inpatient_stay").filter("is_index_stay")
    .join(spark.table(f"{catalog}.gold.dim_hospital"), "hospital_id", "left")
    .join(spark.table(f"{catalog}.gold.dim_payer"), "payer_id", "left")
    .groupBy("discharge_month", "hospital_name", "payer_name", "condition_family")
    .agg(F.count("*").alias("index_stays"),
         F.sum(F.col("readmit_30d").cast("int")).alias("readmissions_30d"),
         F.sum("total_claim_cost").alias("total_cost"),
         F.avg("length_of_stay_days").alias("avg_length_of_stay_days"))
    .withColumn("readmission_rate", F.round(F.col("readmissions_30d") / F.col("index_stays"), 4)))
write_gold(agg, "agg_readmission_monthly")

display(spark.sql(f"""
  SELECT condition_family, SUM(index_stays) stays, SUM(readmissions_30d) readmits,
         ROUND(SUM(readmissions_30d) / SUM(index_stays), 3) rate
  FROM {catalog}.gold.agg_readmission_monthly GROUP BY 1 ORDER BY rate DESC"""))
