-- Live demo / preflight: headline numbers straight from the Gold views (run against hdp_serving).
-- Expected with the course data pack: 853 | 108 | 12.7 | 1125 | 866
SELECT SUM(index_stays)      AS index_stays,
       SUM(readmissions_30d) AS readmissions,
       CAST(100.0 * SUM(readmissions_30d) / SUM(index_stays) AS decimal(5,1)) AS rate_pct,
       (SELECT COUNT(*) FROM rpt.dim_patient)         AS patients,
       (SELECT COUNT(*) FROM rpt.fact_inpatient_stay) AS inpatient_stays
FROM rpt.agg_readmission_monthly;
