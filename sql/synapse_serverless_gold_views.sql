-- =============================================================================
-- Lab 6 - Synapse serverless SQL: views over the Gold Delta tables
-- Run in Synapse Studio -> Develop -> SQL script, connected to "Built-in".
-- Replace <storage_account> with storageAccountName from outputs.json.
-- Authentication: your Entra identity (passthrough); no keys or SAS.
-- =============================================================================

-- 1. Serving database (UTF-8 collation avoids string conversion warnings on Delta/Parquet)
IF DB_ID('hdp_serving') IS NULL
    CREATE DATABASE hdp_serving COLLATE Latin1_General_100_BIN2_UTF8;
GO
USE hdp_serving;
GO

-- 2. External data source pointing at the Gold container
IF NOT EXISTS (SELECT * FROM sys.external_data_sources WHERE name = 'gold')
    CREATE EXTERNAL DATA SOURCE gold
    WITH (LOCATION = 'https://<storage_account>.dfs.core.windows.net/gold');
GO

IF SCHEMA_ID('rpt') IS NULL EXEC('CREATE SCHEMA rpt');
GO

-- 3. Views (one per Gold table)
CREATE OR ALTER VIEW rpt.agg_readmission_monthly AS
SELECT * FROM OPENROWSET(BULK 'agg_readmission_monthly/', DATA_SOURCE = 'gold', FORMAT = 'DELTA') AS r;
GO
CREATE OR ALTER VIEW rpt.fact_inpatient_stay AS
SELECT * FROM OPENROWSET(BULK 'fact_inpatient_stay/', DATA_SOURCE = 'gold', FORMAT = 'DELTA') AS r;
GO
CREATE OR ALTER VIEW rpt.dim_hospital AS
SELECT * FROM OPENROWSET(BULK 'dim_hospital/', DATA_SOURCE = 'gold', FORMAT = 'DELTA') AS r;
GO
CREATE OR ALTER VIEW rpt.dim_payer AS
SELECT * FROM OPENROWSET(BULK 'dim_payer/', DATA_SOURCE = 'gold', FORMAT = 'DELTA') AS r;
GO
CREATE OR ALTER VIEW rpt.dim_patient AS
SELECT * FROM OPENROWSET(BULK 'dim_patient/', DATA_SOURCE = 'gold', FORMAT = 'DELTA') AS r;
GO

-- 4. Smoke tests
SELECT TOP 10 hospital_name,
       SUM(index_stays) AS stays,
       SUM(readmissions_30d) AS readmits,
       CAST(1.0 * SUM(readmissions_30d) / NULLIF(SUM(index_stays), 0) AS decimal(5,3)) AS readmission_rate
FROM rpt.agg_readmission_monthly
GROUP BY hospital_name
HAVING SUM(index_stays) >= 10
ORDER BY readmission_rate DESC;

SELECT condition_family, SUM(total_claim_cost) AS readmit_cost
FROM rpt.fact_inpatient_stay
WHERE readmit_30d = 1
GROUP BY condition_family
ORDER BY readmit_cost DESC;

-- 5. Least privilege for report users (Entra group must exist)
-- CREATE USER [grp-hdp-analysts] FROM EXTERNAL PROVIDER;
-- GRANT SELECT ON SCHEMA::rpt TO [grp-hdp-analysts];
-- Each analyst ALSO needs Storage Blob Data Reader on the gold container (passthrough auth).
