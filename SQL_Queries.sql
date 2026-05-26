Drop table if exists fintechloandata;
Create table fintechloandata(
	Loan_ID varchar(20) primary key,
	Borrower_Entity_Name varchar(50) not null,
	PAN varchar(20) not null,
	Business_Segment varchar(20),
	RBI_Sector_Classification varchar(80),
	Industry_Sector varchar(80),
	State varchar(80),
	City varchar(50),
	Business_Age_Years integer,
	Number_of_Employees integer,
	Annual_Turnover_Cr numeric,
	GST_Registered boolean,
	Loan_Product text,
	Loan_Purpose text,
	Sanctioned_Amount_INR numeric,
	Disbursed_Amount_INR numeric,
	Outstanding_Principal_INR numeric,
	EMI_INR numeric,
	Interest_Rate_Pct numeric,
	Loan_Tenure_Months integer,
	Disbursement_Date date,
	Maturity_Date date,
	Days_Past_Due integer,
	Restructured_Loan_Flag boolean,
	Collateral_Type text,
	Collateral_Value_INR numeric,
	LTV_Ratio numeric,
	Guarantor_Type varchar(50),
	CIBIL_Individual_Score integer,
	CIBIL_Commercial_Rank_1_10 integer,
	Internal_Rating_Grade varchar(6),
	DSCR numeric,
	Debt_to_Equity_Ratio numeric,
	Current_Ratio numeric,
	PAT_Margin_Pct numeric,
	Revenue_Growth_YoY_Pct numeric,
	ROCE_Pct numeric,
	Platform_Vintage_Years numeric,
	Loan_Officer_ID varchar(20),
	Branch_Name text
);

select * from fintechloandata;

-- ============================================================
--  STEP 1 — CREATE BASE VIEW (Foundation for everything)
--  Derives: NPA Class, Loan Status, Overdue Amount,
--           Collateral Coverage, EMI Validation
-- ============================================================

CREATE VIEW V_LOAN_MASTER AS
SELECT *,

  -- 1A. NPA Classification (RBI IRACP Norms)
  CASE
    WHEN Days_Past_Due = 0                 THEN 'Standard'
    WHEN Days_Past_Due BETWEEN 1  AND 29   THEN 'SMA-0'
    WHEN Days_Past_Due BETWEEN 30 AND 59   THEN 'SMA-1'
    WHEN Days_Past_Due BETWEEN 60 AND 89   THEN 'SMA-2'
    WHEN Days_Past_Due BETWEEN 90 AND 364  THEN 'Sub-Standard NPA'
    WHEN Days_Past_Due BETWEEN 365 AND 729 THEN 'Doubtful NPA - D1'
    ELSE                                        'Loss Asset'
  END AS NPA_Classification,

  -- 1B. Loan Status
  CASE
    WHEN Maturity_Date < '2024-12-31' AND Days_Past_Due = 0 THEN 'Closed'
    WHEN Days_Past_Due >= 90                                  THEN 'NPA - Active'
    WHEN Days_Past_Due BETWEEN 30 AND 89                     THEN 'Active - Watchlist'
    WHEN Days_Past_Due BETWEEN 1  AND 29                     THEN 'Active - Watchlist'
    ELSE                                                           'Active'
  END AS Loan_Status,

  -- 1C. Overdue Amount (EMI x months overdue, capped at 12)
  ROUND(EMI_INR * LEAST(FLOOR(Days_Past_Due / 30.0), 12), 0) AS Overdue_Amount_INR,

  -- 1D. Collateral Coverage Ratio
  ROUND(Collateral_Value_INR * 1.0 / NULLIF(Disbursed_Amount_INR, 0), 2)
      AS Collateral_Coverage_Ratio,

  -- 1E. Recalculated EMI (Reducing Balance Method — validate against given EMI)
  ROUND(
    Disbursed_Amount_INR
    * (Interest_Rate_Pct / 100.0 / 12)
    / (1 - POWER(1 + Interest_Rate_Pct / 100.0 / 12, -Loan_Tenure_Months))
  , 0) AS Calculated_EMI_INR

FROM fintechloandata;

select * from V_LOAN_MASTER;


-- ============================================================
--  STEP 2 — ADD PROVISION (RBI IRACP Provisioning Norms)
-- ============================================================

CREATE VIEW V_LOAN_WITH_PROVISION AS
SELECT *,

  ROUND(Outstanding_Principal_INR *
    CASE NPA_Classification
      WHEN 'Standard'           THEN 0.005   -- 0.5%
      WHEN 'SMA-0'              THEN 0.005   -- 0.5%
      WHEN 'SMA-1'              THEN 0.075   -- 7.5%
      WHEN 'SMA-2'              THEN 0.100   -- 10%
      WHEN 'Sub-Standard NPA'   THEN 0.250   -- 25%
      WHEN 'Doubtful NPA - D1'  THEN 0.400   -- 40%
      WHEN 'Loss Asset'         THEN 1.000   -- 100%
      ELSE                           0.005
    END
  , 0) AS Provision_Amount_INR

FROM V_LOAN_MASTER;

select * from V_LOAN_WITH_PROVISION;


-- ============================================================
--  STEP 3 — PD SCORECARD + LGD + EAD + EXPECTED LOSS
-- ============================================================

CREATE VIEW V_LOAN_RISK AS
SELECT *,

  -- 3A. Credit Score (out of 100)
  (
    CASE WHEN CIBIL_Individual_Score >= 750 THEN 25
         WHEN CIBIL_Individual_Score >= 700 THEN 18
         WHEN CIBIL_Individual_Score >= 650 THEN 10
         WHEN CIBIL_Individual_Score >= 600 THEN 4
         ELSE 0 END
    +
    CASE WHEN DSCR >= 2.0  THEN 25
         WHEN DSCR >= 1.5  THEN 18
         WHEN DSCR >= 1.25 THEN 12
         WHEN DSCR >= 1.0  THEN 5
         ELSE 0 END
    +
    CASE WHEN Debt_to_Equity_Ratio <= 1.0 THEN 15
         WHEN Debt_to_Equity_Ratio <= 2.0 THEN 10
         WHEN Debt_to_Equity_Ratio <= 4.0 THEN 5
         ELSE 0 END
    +
    CASE WHEN Current_Ratio >= 2.0 THEN 15
         WHEN Current_Ratio >= 1.5 THEN 10
         WHEN Current_Ratio >= 1.0 THEN 5
         ELSE 0 END
    +
    CASE WHEN Business_Age_Years >= 10 THEN 10
         WHEN Business_Age_Years >= 5  THEN 7
         WHEN Business_Age_Years >= 2  THEN 3
         ELSE 0 END
    +
    CASE WHEN Restructured_Loan_Flag = 'No' THEN 10
         ELSE 0 END
  ) AS Credit_Score_100,

  -- 3B. Risk Band
  CASE
    WHEN (
      CASE WHEN CIBIL_Individual_Score >= 750 THEN 25 WHEN CIBIL_Individual_Score >= 700 THEN 18 WHEN CIBIL_Individual_Score >= 650 THEN 10 WHEN CIBIL_Individual_Score >= 600 THEN 4 ELSE 0 END +
      CASE WHEN DSCR >= 2.0 THEN 25 WHEN DSCR >= 1.5 THEN 18 WHEN DSCR >= 1.25 THEN 12 WHEN DSCR >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Debt_to_Equity_Ratio <= 1.0 THEN 15 WHEN Debt_to_Equity_Ratio <= 2.0 THEN 10 WHEN Debt_to_Equity_Ratio <= 4.0 THEN 5 ELSE 0 END +
      CASE WHEN Current_Ratio >= 2.0 THEN 15 WHEN Current_Ratio >= 1.5 THEN 10 WHEN Current_Ratio >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Business_Age_Years >= 10 THEN 10 WHEN Business_Age_Years >= 5 THEN 7 WHEN Business_Age_Years >= 2 THEN 3 ELSE 0 END +
      CASE WHEN Restructured_Loan_Flag = 'No' THEN 10 ELSE 0 END
    ) >= 75 THEN 'Low Risk'
    WHEN (
      CASE WHEN CIBIL_Individual_Score >= 750 THEN 25 WHEN CIBIL_Individual_Score >= 700 THEN 18 WHEN CIBIL_Individual_Score >= 650 THEN 10 WHEN CIBIL_Individual_Score >= 600 THEN 4 ELSE 0 END +
      CASE WHEN DSCR >= 2.0 THEN 25 WHEN DSCR >= 1.5 THEN 18 WHEN DSCR >= 1.25 THEN 12 WHEN DSCR >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Debt_to_Equity_Ratio <= 1.0 THEN 15 WHEN Debt_to_Equity_Ratio <= 2.0 THEN 10 WHEN Debt_to_Equity_Ratio <= 4.0 THEN 5 ELSE 0 END +
      CASE WHEN Current_Ratio >= 2.0 THEN 15 WHEN Current_Ratio >= 1.5 THEN 10 WHEN Current_Ratio >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Business_Age_Years >= 10 THEN 10 WHEN Business_Age_Years >= 5 THEN 7 WHEN Business_Age_Years >= 2 THEN 3 ELSE 0 END +
      CASE WHEN Restructured_Loan_Flag = 'No' THEN 10 ELSE 0 END
    ) >= 55 THEN 'Moderate Risk'
    WHEN (
      CASE WHEN CIBIL_Individual_Score >= 750 THEN 25 WHEN CIBIL_Individual_Score >= 700 THEN 18 WHEN CIBIL_Individual_Score >= 650 THEN 10 WHEN CIBIL_Individual_Score >= 600 THEN 4 ELSE 0 END +
      CASE WHEN DSCR >= 2.0 THEN 25 WHEN DSCR >= 1.5 THEN 18 WHEN DSCR >= 1.25 THEN 12 WHEN DSCR >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Debt_to_Equity_Ratio <= 1.0 THEN 15 WHEN Debt_to_Equity_Ratio <= 2.0 THEN 10 WHEN Debt_to_Equity_Ratio <= 4.0 THEN 5 ELSE 0 END +
      CASE WHEN Current_Ratio >= 2.0 THEN 15 WHEN Current_Ratio >= 1.5 THEN 10 WHEN Current_Ratio >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Business_Age_Years >= 10 THEN 10 WHEN Business_Age_Years >= 5 THEN 7 WHEN Business_Age_Years >= 2 THEN 3 ELSE 0 END +
      CASE WHEN Restructured_Loan_Flag = 'No' THEN 10 ELSE 0 END
    ) >= 35 THEN 'High Risk'
    ELSE 'Very High Risk'
  END AS Risk_Band,

  -- 3C. Derived PD (benchmarked against CIBIL bureau default rates)
  CASE
    WHEN (
      CASE WHEN CIBIL_Individual_Score >= 750 THEN 25 WHEN CIBIL_Individual_Score >= 700 THEN 18 WHEN CIBIL_Individual_Score >= 650 THEN 10 WHEN CIBIL_Individual_Score >= 600 THEN 4 ELSE 0 END +
      CASE WHEN DSCR >= 2.0 THEN 25 WHEN DSCR >= 1.5 THEN 18 WHEN DSCR >= 1.25 THEN 12 WHEN DSCR >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Debt_to_Equity_Ratio <= 1.0 THEN 15 WHEN Debt_to_Equity_Ratio <= 2.0 THEN 10 WHEN Debt_to_Equity_Ratio <= 4.0 THEN 5 ELSE 0 END +
      CASE WHEN Current_Ratio >= 2.0 THEN 15 WHEN Current_Ratio >= 1.5 THEN 10 WHEN Current_Ratio >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Business_Age_Years >= 10 THEN 10 WHEN Business_Age_Years >= 5 THEN 7 WHEN Business_Age_Years >= 2 THEN 3 ELSE 0 END +
      CASE WHEN Restructured_Loan_Flag = 'No' THEN 10 ELSE 0 END
    ) >= 75 THEN 0.02
    WHEN (
      CASE WHEN CIBIL_Individual_Score >= 750 THEN 25 WHEN CIBIL_Individual_Score >= 700 THEN 18 WHEN CIBIL_Individual_Score >= 650 THEN 10 WHEN CIBIL_Individual_Score >= 600 THEN 4 ELSE 0 END +
      CASE WHEN DSCR >= 2.0 THEN 25 WHEN DSCR >= 1.5 THEN 18 WHEN DSCR >= 1.25 THEN 12 WHEN DSCR >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Debt_to_Equity_Ratio <= 1.0 THEN 15 WHEN Debt_to_Equity_Ratio <= 2.0 THEN 10 WHEN Debt_to_Equity_Ratio <= 4.0 THEN 5 ELSE 0 END +
      CASE WHEN Current_Ratio >= 2.0 THEN 15 WHEN Current_Ratio >= 1.5 THEN 10 WHEN Current_Ratio >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Business_Age_Years >= 10 THEN 10 WHEN Business_Age_Years >= 5 THEN 7 WHEN Business_Age_Years >= 2 THEN 3 ELSE 0 END +
      CASE WHEN Restructured_Loan_Flag = 'No' THEN 10 ELSE 0 END
    ) >= 55 THEN 0.08
    WHEN (
      CASE WHEN CIBIL_Individual_Score >= 750 THEN 25 WHEN CIBIL_Individual_Score >= 700 THEN 18 WHEN CIBIL_Individual_Score >= 650 THEN 10 WHEN CIBIL_Individual_Score >= 600 THEN 4 ELSE 0 END +
      CASE WHEN DSCR >= 2.0 THEN 25 WHEN DSCR >= 1.5 THEN 18 WHEN DSCR >= 1.25 THEN 12 WHEN DSCR >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Debt_to_Equity_Ratio <= 1.0 THEN 15 WHEN Debt_to_Equity_Ratio <= 2.0 THEN 10 WHEN Debt_to_Equity_Ratio <= 4.0 THEN 5 ELSE 0 END +
      CASE WHEN Current_Ratio >= 2.0 THEN 15 WHEN Current_Ratio >= 1.5 THEN 10 WHEN Current_Ratio >= 1.0 THEN 5 ELSE 0 END +
      CASE WHEN Business_Age_Years >= 10 THEN 10 WHEN Business_Age_Years >= 5 THEN 7 WHEN Business_Age_Years >= 2 THEN 3 ELSE 0 END +
      CASE WHEN Restructured_Loan_Flag = 'No' THEN 10 ELSE 0 END
    ) >= 35 THEN 0.22
    ELSE 0.55
  END AS Derived_PD,

  -- 3D. Derived LGD (1 minus recovery from collateral)
  ROUND(
    1 - LEAST(
      Collateral_Value_INR * 1.0 / NULLIF(Outstanding_Principal_INR, 0),
      1.0
    )
  , 3) AS Derived_LGD,

  -- 3E. EAD (Exposure at Default)
  Outstanding_Principal_INR AS Derived_EAD

FROM V_LOAN_WITH_PROVISION;

select * from V_LOAN_RISK;


-- ============================================================
--  STEP 4 — FINAL VIEW WITH EXPECTED LOSS
-- ============================================================

CREATE VIEW V_LOAN_FINAL AS
SELECT *,
  ROUND(Derived_PD * Derived_LGD * Derived_EAD, 0) AS Expected_Loss_INR
FROM V_LOAN_RISK;

select * from V_LOAN_FINAL;

-- ============================================================
-- ══════════════════════════════════════════════════════════
--  THE 10 ANALYSIS QUERIES
--  Run each one separately. Export results to Excel.
-- ══════════════════════════════════════════════════════════
-- ============================================================


-- ============================================================
--  QUERY 1 — PORTFOLIO KPI SUMMARY
--  What: Top-level portfolio health metrics
--  Use in: Power BI KPI cards, Executive Summary slide
-- ============================================================

SELECT
  COUNT(*)                                          AS Total_Loans,
  COUNT(DISTINCT Business_Segment)                  AS Segments,
  COUNT(DISTINCT Industry_Sector)                   AS Industries,
  COUNT(DISTINCT State)                             AS States,

  -- Portfolio Size
  SUM(Disbursed_Amount_INR)                         AS Total_Disbursed_INR,
  SUM(Outstanding_Principal_INR)                    AS Total_Outstanding_INR,
  SUM(Overdue_Amount_INR)                           AS Total_Overdue_INR,
  SUM(Provision_Amount_INR)                         AS Total_Provision_INR,
  SUM(Expected_Loss_INR)                            AS Total_Expected_Loss_INR,

  -- NPA Metrics
  SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END)                            AS NPA_Accounts,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN Outstanding_Principal_INR ELSE 0 END)
      / SUM(Outstanding_Principal_INR), 2)          AS Gross_NPA_Ratio_Pct,

  ROUND(100.0 * (
      SUM(CASE WHEN NPA_Classification IN
          ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
          THEN Outstanding_Principal_INR - Provision_Amount_INR ELSE 0 END))
      / SUM(Outstanding_Principal_INR), 2)          AS Net_NPA_Ratio_Pct,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN Provision_Amount_INR ELSE 0 END)
      / NULLIF(SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN Outstanding_Principal_INR ELSE 0 END), 0), 2)
                                                    AS Provision_Coverage_Ratio_Pct,

  -- Portfolio Averages
  ROUND(AVG(Interest_Rate_Pct), 2)                  AS Avg_Interest_Rate_Pct,
  ROUND(AVG(Loan_Tenure_Months), 1)                 AS Avg_Tenure_Months,
  ROUND(AVG(CIBIL_Individual_Score), 0)             AS Avg_CIBIL_Score,
  ROUND(AVG(DSCR), 2)                               AS Avg_DSCR,
  ROUND(AVG(LTV_Ratio), 2)                          AS Avg_LTV_Ratio,

  -- Watchlist
  SUM(CASE WHEN NPA_Classification IN ('SMA-0','SMA-1','SMA-2')
      THEN 1 ELSE 0 END)                            AS SMA_Accounts,
  SUM(CASE WHEN Restructured_Loan_Flag = 'Yes'
      THEN 1 ELSE 0 END)                            AS Restructured_Loans,
  SUM(CASE WHEN Loan_Status = 'Closed'
      THEN 1 ELSE 0 END)                            AS Closed_Loans

FROM V_LOAN_FINAL;


-- ============================================================
--  QUERY 2 — NPA AGING BUCKET ANALYSIS
--  What: DPD-wise breakdown of accounts, outstanding, provision
--  Use in: Aging bucket bar chart, NPA dashboard page
-- ============================================================

SELECT
  NPA_Classification                                AS Bucket,
  CASE NPA_Classification
    WHEN 'Standard'           THEN '0 DPD'
    WHEN 'SMA-0'              THEN '1 - 29 DPD'
    WHEN 'SMA-1'              THEN '30 - 59 DPD'
    WHEN 'SMA-2'              THEN '60 - 89 DPD'
    WHEN 'Sub-Standard NPA'   THEN '90 - 364 DPD'
    WHEN 'Doubtful NPA - D1'  THEN '365 - 729 DPD'
    WHEN 'Loss Asset'         THEN '730+ DPD'
  END                                               AS DPD_Range,

  COUNT(*)                                          AS No_of_Accounts,
  SUM(Outstanding_Principal_INR)                    AS Total_Outstanding_INR,
  SUM(Overdue_Amount_INR)                           AS Total_Overdue_INR,
  SUM(Provision_Amount_INR)                         AS Total_Provision_INR,
  SUM(Expected_Loss_INR)                            AS Total_Expected_Loss_INR,

  ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER(), 2)
                                                    AS Account_Share_Pct,
  ROUND(100.0 * SUM(Outstanding_Principal_INR)
      / SUM(SUM(Outstanding_Principal_INR)) OVER(), 2)
                                                    AS Outstanding_Share_Pct,

  ROUND(AVG(Derived_PD) * 100, 2)                  AS Avg_PD_Pct,
  ROUND(AVG(Derived_LGD) * 100, 2)                 AS Avg_LGD_Pct,
  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,
  ROUND(AVG(CIBIL_Individual_Score), 0)             AS Avg_CIBIL

FROM V_LOAN_FINAL
GROUP BY NPA_Classification
ORDER BY
  CASE NPA_Classification
    WHEN 'Standard'          THEN 1
    WHEN 'SMA-0'             THEN 2
    WHEN 'SMA-1'             THEN 3
    WHEN 'SMA-2'             THEN 4
    WHEN 'Sub-Standard NPA'  THEN 5
    WHEN 'Doubtful NPA - D1' THEN 6
    WHEN 'Loss Asset'        THEN 7
  END;


-- ============================================================
--  QUERY 3 — SEGMENT-WISE NPA ANALYSIS
--  What: Risk profile of Micro vs MSME vs SME vs Corporate
--  Use in: Segment comparison bar chart, donut chart
-- ============================================================

SELECT
  Business_Segment,
  COUNT(*)                                          AS Total_Loans,
  SUM(Disbursed_Amount_INR)                         AS Total_Disbursed_INR,
  SUM(Outstanding_Principal_INR)                    AS Total_Outstanding_INR,

  SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END)                            AS NPA_Accounts,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN Outstanding_Principal_INR ELSE 0 END)
      / SUM(Outstanding_Principal_INR), 2)          AS Gross_NPA_Ratio_Pct,

  SUM(CASE WHEN NPA_Classification IN ('SMA-0','SMA-1','SMA-2')
      THEN 1 ELSE 0 END)                            AS SMA_Accounts,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN ('SMA-0','SMA-1','SMA-2')
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS SMA_Ratio_Pct,

  SUM(Provision_Amount_INR)                         AS Total_Provision_INR,
  SUM(Expected_Loss_INR)                            AS Total_EL_INR,
  ROUND(AVG(Derived_PD) * 100, 2)                  AS Avg_PD_Pct,
  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,
  ROUND(AVG(CIBIL_Individual_Score), 0)             AS Avg_CIBIL,
  ROUND(AVG(Interest_Rate_Pct), 2)                  AS Avg_Interest_Rate_Pct,
  ROUND(AVG(LTV_Ratio), 2)                          AS Avg_LTV

FROM V_LOAN_FINAL
GROUP BY Business_Segment
ORDER BY Gross_NPA_Ratio_Pct DESC;


-- ============================================================
--  QUERY 4 — INDUSTRY-WISE RISK RANKING
--  What: Which industries carry most credit risk?
--  Use in: Industry risk bar chart, heatmap
-- ============================================================

SELECT
  Industry_Sector,
  COUNT(*)                                          AS Total_Loans,
  SUM(Outstanding_Principal_INR)                    AS Total_Outstanding_INR,

  ROUND(100.0 * SUM(Outstanding_Principal_INR)
      / SUM(SUM(Outstanding_Principal_INR)) OVER(), 2)
                                                    AS Portfolio_Concentration_Pct,

  SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END)                            AS NPA_Count,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN Outstanding_Principal_INR ELSE 0 END)
      / NULLIF(SUM(Outstanding_Principal_INR), 0), 2)
                                                    AS Gross_NPA_Ratio_Pct,

  SUM(Expected_Loss_INR)                            AS Total_EL_INR,
  ROUND(AVG(Derived_PD) * 100, 2)                  AS Avg_PD_Pct,
  ROUND(AVG(Derived_LGD) * 100, 2)                 AS Avg_LGD_Pct,
  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,
  ROUND(AVG(Interest_Rate_Pct), 2)                  AS Avg_Rate_Pct,

  -- Concentration Risk Flag
  CASE
    WHEN ROUND(100.0 * SUM(Outstanding_Principal_INR)
        / SUM(SUM(Outstanding_Principal_INR)) OVER(), 2) > 10
    THEN '⚠ High Concentration'
    ELSE 'Normal'
  END                                               AS Concentration_Flag,

  RANK() OVER (ORDER BY SUM(Expected_Loss_INR) DESC) AS EL_Rank

FROM V_LOAN_FINAL
GROUP BY Industry_Sector
ORDER BY Total_EL_INR DESC;


-- ============================================================
--  QUERY 5 — STATE-WISE GEOGRAPHIC CONCENTRATION
--  What: Portfolio distribution and NPA by state
--  Use in: India map visual in Power BI
-- ============================================================

SELECT
  State,
  COUNT(*)                                          AS Total_Loans,
  SUM(Disbursed_Amount_INR)                         AS Total_Disbursed_INR,
  SUM(Outstanding_Principal_INR)                    AS Total_Outstanding_INR,

  ROUND(100.0 * SUM(Outstanding_Principal_INR)
      / SUM(SUM(Outstanding_Principal_INR)) OVER(), 2)
                                                    AS Portfolio_Share_Pct,

  SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END)                            AS NPA_Accounts,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN Outstanding_Principal_INR ELSE 0 END)
      / NULLIF(SUM(Outstanding_Principal_INR), 0), 2)
                                                    AS Gross_NPA_Ratio_Pct,

  SUM(Provision_Amount_INR)                         AS Total_Provision_INR,
  SUM(Expected_Loss_INR)                            AS Total_EL_INR,
  ROUND(AVG(CIBIL_Individual_Score), 0)             AS Avg_CIBIL,
  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,

  -- Risk Flag for map color coding
  CASE
    WHEN ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
        ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
        THEN Outstanding_Principal_INR ELSE 0 END)
        / NULLIF(SUM(Outstanding_Principal_INR), 0), 2) > 8
    THEN 'High Risk State'
    WHEN ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
        ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
        THEN Outstanding_Principal_INR ELSE 0 END)
        / NULLIF(SUM(Outstanding_Principal_INR), 0), 2) > 4
    THEN 'Moderate Risk State'
    ELSE 'Low Risk State'
  END                                               AS State_Risk_Category

FROM V_LOAN_FINAL
GROUP BY State
ORDER BY Total_Outstanding_INR DESC;


-- ============================================================
--  QUERY 6 — VINTAGE COHORT DEFAULT ANALYSIS
--  What: Which loan batches (by year) performed worst?
--  Use in: Line chart — Default Rate by Disbursement Year
-- ============================================================

SELECT
  YEAR(Disbursement_Date)                           AS Disbursement_Year,
  COUNT(*)                                          AS Total_Loans,
  SUM(Disbursed_Amount_INR)                         AS Total_Disbursed_INR,

  SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END)                            AS Defaulted_Loans,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS Default_Rate_Pct,

  SUM(CASE WHEN NPA_Classification IN ('SMA-0','SMA-1','SMA-2')
      THEN 1 ELSE 0 END)                            AS SMA_Accounts,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN ('SMA-0','SMA-1','SMA-2')
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS SMA_Rate_Pct,

  SUM(Expected_Loss_INR)                            AS Total_EL_INR,
  ROUND(AVG(Derived_PD) * 100, 2)                  AS Avg_PD_Pct,
  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,
  ROUND(AVG(CIBIL_Individual_Score), 0)             AS Avg_CIBIL,
  ROUND(AVG(Interest_Rate_Pct), 2)                  AS Avg_Rate_Pct

  -- Insight: 2020-21 batches likely show highest default rate (COVID impact)

FROM V_LOAN_FINAL
GROUP BY YEAR(Disbursement_Date)
ORDER BY Disbursement_Year;


-- ============================================================
--  QUERY 7 — COLLATERAL & SECURITY ANALYSIS
--  What: Does better collateral = lower NPA?
--  Use in: Scatter plot, collateral type bar chart
-- ============================================================

SELECT
  Collateral_Type,
  COUNT(*)                                          AS Total_Loans,
  ROUND(AVG(Collateral_Coverage_Ratio), 2)          AS Avg_Coverage_Ratio,
  ROUND(AVG(LTV_Ratio), 2)                          AS Avg_LTV,

  SUM(CASE WHEN LTV_Ratio > 0.85
      THEN 1 ELSE 0 END)                            AS High_LTV_Count,
  ROUND(100.0 * SUM(CASE WHEN LTV_Ratio > 0.85
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS High_LTV_Pct,

  SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END)                            AS NPA_Count,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS NPA_Rate_Pct,

  ROUND(AVG(Derived_LGD) * 100, 2)                 AS Avg_LGD_Pct,
  SUM(Expected_Loss_INR)                            AS Total_EL_INR

  -- Insight: Unsecured/CGTMSE should show highest NPA rate
  -- Insight: Property-backed should show lowest LGD

FROM V_LOAN_FINAL
GROUP BY Collateral_Type
ORDER BY NPA_Rate_Pct DESC;


-- ============================================================
--  QUERY 8 — PD SCORECARD VALIDATION
--  What: Does your model actually predict defaults correctly?
--  Use in: Model validation table, interview talking point
-- ============================================================

SELECT
  Risk_Band,
  Credit_Score_100,
  COUNT(*)                                          AS Total_Loans,
  ROUND(AVG(Derived_PD) * 100, 2)                  AS Model_PD_Pct,

  -- Actual default rate from data
  SUM(CASE WHEN Days_Past_Due >= 90
      THEN 1 ELSE 0 END)                            AS Actual_Defaults,

  ROUND(100.0 * SUM(CASE WHEN Days_Past_Due >= 90
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS Actual_Default_Rate_Pct,

  -- Gap between model and actual (smaller = better model)
  ROUND(ABS(
    ROUND(AVG(Derived_PD) * 100, 2) -
    ROUND(100.0 * SUM(CASE WHEN Days_Past_Due >= 90
        THEN 1 ELSE 0 END) / COUNT(*), 2)
  ), 2)                                             AS Model_vs_Actual_Gap_Pct,

  ROUND(AVG(CIBIL_Individual_Score), 0)             AS Avg_CIBIL,
  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,
  ROUND(AVG(Days_Past_Due), 1)                      AS Avg_DPD,
  SUM(Expected_Loss_INR)                            AS Total_EL_INR

  -- If Actual_Default_Rate ≈ Model_PD → Scorecard is validated ✅
  -- If gap is large → scorecard needs recalibration

FROM V_LOAN_FINAL
GROUP BY Risk_Band, Credit_Score_100
ORDER BY
  CASE Risk_Band
    WHEN 'Low Risk'       THEN 1
    WHEN 'Moderate Risk'  THEN 2
    WHEN 'High Risk'      THEN 3
    WHEN 'Very High Risk' THEN 4
  END;


-- ============================================================
--  QUERY 9 — BRANCH & LOAN OFFICER PERFORMANCE
--  What: Which branches/officers originated the riskiest loans?
--  Use in: Branch NPA table, officer accountability heatmap
-- ============================================================

SELECT
  Branch_Name,
  Loan_Officer_ID,
  COUNT(*)                                          AS Loans_Originated,
  SUM(Disbursed_Amount_INR)                         AS Total_Disbursed_INR,
  SUM(Outstanding_Principal_INR)                    AS Total_Outstanding_INR,

  SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END)                            AS NPA_Accounts,

  ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
      ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS NPA_Rate_Pct,

  SUM(CASE WHEN NPA_Classification IN ('SMA-1','SMA-2')
      THEN 1 ELSE 0 END)                            AS Early_Warning_Accounts,

  SUM(Provision_Amount_INR)                         AS Total_Provision_INR,
  SUM(Expected_Loss_INR)                            AS Total_EL_INR,
  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,
  ROUND(AVG(CIBIL_Individual_Score), 0)             AS Avg_CIBIL,

  -- Officer Risk Grade
  CASE
    WHEN ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
        ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
        THEN 1 ELSE 0 END) / COUNT(*), 2) > 10
    THEN '🔴 High Risk Officer'
    WHEN ROUND(100.0 * SUM(CASE WHEN NPA_Classification IN
        ('Sub-Standard NPA','Doubtful NPA - D1','Loss Asset')
        THEN 1 ELSE 0 END) / COUNT(*), 2) > 5
    THEN '🟡 Medium Risk Officer'
    ELSE '🟢 Low Risk Officer'
  END                                               AS Officer_Risk_Grade

FROM V_LOAN_FINAL
GROUP BY Branch_Name, Loan_Officer_ID
ORDER BY Total_EL_INR DESC
LIMIT 20;


-- ============================================================
--  QUERY 10 — TRIPLE RED FLAG WATCHLIST
--  What: Loans with 3 simultaneous risk signals — highest priority
--  Use in: Early warning table, risk alert dashboard
-- ============================================================

SELECT
  Loan_ID,
  Borrower_Entity_Name,
  Business_Segment,
  Industry_Sector,
  State,
  Branch_Name,
  Loan_Officer_ID,

  -- Key Risk Signals
  CIBIL_Individual_Score,
  DSCR,
  Debt_to_Equity_Ratio,
  Current_Ratio,
  Days_Past_Due,
  NPA_Classification,
  Restructured_Loan_Flag,

  -- Financials
  Disbursed_Amount_INR,
  Outstanding_Principal_INR,
  Overdue_Amount_INR,
  Collateral_Value_INR,
  Collateral_Coverage_Ratio,

  -- Risk Metrics
  Credit_Score_100,
  Risk_Band,
  Derived_PD,
  Derived_LGD,
  Expected_Loss_INR,

  -- Flag Details
  'TRIPLE RED FLAG'                                 AS Alert_Type,
  CONCAT(
    CASE WHEN CIBIL_Individual_Score < 650
         THEN 'Low CIBIL (' || CIBIL_Individual_Score || ') | ' ELSE '' END,
    CASE WHEN DSCR < 1.25
         THEN 'Low DSCR (' || ROUND(DSCR,2) || ') | ' ELSE '' END,
    CASE WHEN Days_Past_Due > 0
         THEN 'DPD = ' || Days_Past_Due ELSE '' END
  )                                                 AS Risk_Reasons,

  -- Priority Score (higher = more urgent)
  (Days_Past_Due + (750 - CIBIL_Individual_Score) + ROUND((2.0 - DSCR) * 100))
                                                    AS Urgency_Score

FROM V_LOAN_FINAL
WHERE
  CIBIL_Individual_Score < 650        -- Poor credit history
  AND DSCR < 1.25                     -- Cannot comfortably service debt
  AND Days_Past_Due > 0               -- Already showing stress
ORDER BY Expected_Loss_INR DESC;


-- ============================================================
--  BONUS QUERY — CIBIL SCORE vs ACTUAL DEFAULT CORRELATION
--  What: Proves CIBIL is a valid predictor in your data
--  Use in: Scatter plot, model validation section
-- ============================================================

SELECT
  CASE
    WHEN CIBIL_Individual_Score >= 750 THEN '750-900 (Excellent)'
    WHEN CIBIL_Individual_Score >= 700 THEN '700-749 (Good)'
    WHEN CIBIL_Individual_Score >= 650 THEN '650-699 (Fair)'
    WHEN CIBIL_Individual_Score >= 600 THEN '600-649 (Poor)'
    ELSE                                    'Below 600 (Very Poor)'
  END                                               AS CIBIL_Band,

  COUNT(*)                                          AS Total_Loans,
  ROUND(AVG(Days_Past_Due), 1)                      AS Avg_DPD,

  SUM(CASE WHEN Days_Past_Due >= 90
      THEN 1 ELSE 0 END)                            AS Defaults,

  ROUND(100.0 * SUM(CASE WHEN Days_Past_Due >= 90
      THEN 1 ELSE 0 END) / COUNT(*), 2)             AS Actual_Default_Rate_Pct,

  ROUND(AVG(DSCR), 2)                              AS Avg_DSCR,
  ROUND(AVG(Expected_Loss_INR), 0)                  AS Avg_EL_Per_Loan

  -- If default rate rises as CIBIL band drops → CIBIL is a valid predictor ✅

FROM V_LOAN_FINAL
GROUP BY CIBIL_Band
ORDER BY
  CASE CIBIL_Band
    WHEN '750-900 (Excellent)' THEN 1
    WHEN '700-749 (Good)'      THEN 2
    WHEN '650-699 (Fair)'      THEN 3
    WHEN '600-649 (Poor)'      THEN 4
    ELSE 5
  END;


-- ============================================================
--  END OF QUERY FILE
--  Next Step: Import results into Power BI
--  Author: [Your Name] | FinTech Capital Credit Risk Project
-- ============================================================

-- Step 1: Drop all views in correct order
DROP VIEW IF EXISTS v_loan_final CASCADE;
DROP VIEW IF EXISTS v_loan_risk CASCADE;
DROP VIEW IF EXISTS v_loan_with_provision CASCADE;
DROP VIEW IF EXISTS v_loan_master CASCADE;

-- Step 2: Recreate v_loan_master
CREATE VIEW v_loan_master AS
SELECT *,
  CASE
    WHEN days_past_due = 0                  THEN 'Standard'
    WHEN days_past_due BETWEEN 1  AND 29    THEN 'SMA-0'
    WHEN days_past_due BETWEEN 30 AND 59    THEN 'SMA-1'
    WHEN days_past_due BETWEEN 60 AND 89    THEN 'SMA-2'
    WHEN days_past_due BETWEEN 90 AND 364   THEN 'Sub-Standard NPA'
    WHEN days_past_due BETWEEN 365 AND 729  THEN 'Doubtful NPA - D1'
    ELSE                                         'Loss Asset'
  END AS npa_classification,
  CASE
    WHEN maturity_date < '2024-12-31'
    AND days_past_due = 0                   THEN 'Closed'
    WHEN days_past_due >= 90                THEN 'NPA - Active'
    WHEN days_past_due BETWEEN 30 AND 89   THEN 'Active - Watchlist'
    WHEN days_past_due BETWEEN 1  AND 29   THEN 'Active - Watchlist'
    ELSE                                        'Active'
  END AS loan_status,
  ROUND(emi_inr * LEAST(
    FLOOR(days_past_due / 30.0), 12)
  , 0) AS overdue_amount_inr,
  ROUND(collateral_value_inr * 1.0
    / NULLIF(disbursed_amount_inr, 0)
  , 2) AS collateral_coverage_ratio,
  ROUND(
    disbursed_amount_inr
    * (interest_rate_pct / 100.0 / 12)
    / (1 - POWER(
        1 + interest_rate_pct / 100.0 / 12,
        -loan_tenure_months))
  , 0) AS calculated_emi_inr
FROM fintechloandata;

select * from v_loan_master;


-- Step 3: Recreate v_loan_with_provision
CREATE VIEW v_loan_with_provision AS
SELECT *,
  ROUND(outstanding_principal_inr *
    CASE npa_classification
      WHEN 'Standard'           THEN 0.005
      WHEN 'SMA-0'              THEN 0.005
      WHEN 'SMA-1'              THEN 0.075
      WHEN 'SMA-2'              THEN 0.100
      WHEN 'Sub-Standard NPA'   THEN 0.250
      WHEN 'Doubtful NPA - D1'  THEN 0.400
      WHEN 'Loss Asset'         THEN 1.000
      ELSE                           0.005
    END
  , 0) AS provision_amount_inr
FROM v_loan_master;

select * from v_loan_with_provision;

-- Step 4: Recreate v_loan_risk with PD + LGD
CREATE VIEW v_loan_risk AS
SELECT *,

  -- Credit Score
  (
    CASE WHEN cibil_individual_score >= 750 THEN 25
         WHEN cibil_individual_score >= 700 THEN 18
         WHEN cibil_individual_score >= 650 THEN 10
         WHEN cibil_individual_score >= 600 THEN 4
         ELSE 0 END
    +
    CASE WHEN dscr >= 2.0  THEN 25
         WHEN dscr >= 1.5  THEN 18
         WHEN dscr >= 1.25 THEN 12
         WHEN dscr >= 1.0  THEN 5
         ELSE 0 END
    +
    CASE WHEN debt_to_equity_ratio <= 1.0 THEN 15
         WHEN debt_to_equity_ratio <= 2.0 THEN 10
         WHEN debt_to_equity_ratio <= 4.0 THEN 5
         ELSE 0 END
    +
    CASE WHEN current_ratio >= 2.0 THEN 15
         WHEN current_ratio >= 1.5 THEN 10
         WHEN current_ratio >= 1.0 THEN 5
         ELSE 0 END
    +
    CASE WHEN business_age_years >= 10 THEN 10
         WHEN business_age_years >= 5  THEN 7
         WHEN business_age_years >= 2  THEN 3
         ELSE 0 END
    +
    CASE WHEN restructured_loan_flag = 'No' THEN 10
         ELSE 0 END
  ) AS credit_score_100,

  -- Risk Band
  CASE
    WHEN (
      CASE WHEN cibil_individual_score >= 750 THEN 25
           WHEN cibil_individual_score >= 700 THEN 18
           WHEN cibil_individual_score >= 650 THEN 10
           WHEN cibil_individual_score >= 600 THEN 4
           ELSE 0 END
      +
      CASE WHEN dscr >= 2.0  THEN 25
           WHEN dscr >= 1.5  THEN 18
           WHEN dscr >= 1.25 THEN 12
           WHEN dscr >= 1.0  THEN 5
           ELSE 0 END
      +
      CASE WHEN debt_to_equity_ratio <= 1.0 THEN 15
           WHEN debt_to_equity_ratio <= 2.0 THEN 10
           WHEN debt_to_equity_ratio <= 4.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN current_ratio >= 2.0 THEN 15
           WHEN current_ratio >= 1.5 THEN 10
           WHEN current_ratio >= 1.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN business_age_years >= 10 THEN 10
           WHEN business_age_years >= 5  THEN 7
           WHEN business_age_years >= 2  THEN 3
           ELSE 0 END
      +
      CASE WHEN restructured_loan_flag = 'No' THEN 10
           ELSE 0 END
    ) >= 75 THEN 'Low Risk'
    WHEN (
      CASE WHEN cibil_individual_score >= 750 THEN 25
           WHEN cibil_individual_score >= 700 THEN 18
           WHEN cibil_individual_score >= 650 THEN 10
           WHEN cibil_individual_score >= 600 THEN 4
           ELSE 0 END
      +
      CASE WHEN dscr >= 2.0  THEN 25
           WHEN dscr >= 1.5  THEN 18
           WHEN dscr >= 1.25 THEN 12
           WHEN dscr >= 1.0  THEN 5
           ELSE 0 END
      +
      CASE WHEN debt_to_equity_ratio <= 1.0 THEN 15
           WHEN debt_to_equity_ratio <= 2.0 THEN 10
           WHEN debt_to_equity_ratio <= 4.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN current_ratio >= 2.0 THEN 15
           WHEN current_ratio >= 1.5 THEN 10
           WHEN current_ratio >= 1.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN business_age_years >= 10 THEN 10
           WHEN business_age_years >= 5  THEN 7
           WHEN business_age_years >= 2  THEN 3
           ELSE 0 END
      +
      CASE WHEN restructured_loan_flag = 'No' THEN 10
           ELSE 0 END
    ) >= 55 THEN 'Moderate Risk'
    WHEN (
      CASE WHEN cibil_individual_score >= 750 THEN 25
           WHEN cibil_individual_score >= 700 THEN 18
           WHEN cibil_individual_score >= 650 THEN 10
           WHEN cibil_individual_score >= 600 THEN 4
           ELSE 0 END
      +
      CASE WHEN dscr >= 2.0  THEN 25
           WHEN dscr >= 1.5  THEN 18
           WHEN dscr >= 1.25 THEN 12
           WHEN dscr >= 1.0  THEN 5
           ELSE 0 END
      +
      CASE WHEN debt_to_equity_ratio <= 1.0 THEN 15
           WHEN debt_to_equity_ratio <= 2.0 THEN 10
           WHEN debt_to_equity_ratio <= 4.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN current_ratio >= 2.0 THEN 15
           WHEN current_ratio >= 1.5 THEN 10
           WHEN current_ratio >= 1.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN business_age_years >= 10 THEN 10
           WHEN business_age_years >= 5  THEN 7
           WHEN business_age_years >= 2  THEN 3
           ELSE 0 END
      +
      CASE WHEN restructured_loan_flag = 'No' THEN 10
           ELSE 0 END
    ) >= 35 THEN 'High Risk'
    ELSE 'Very High Risk'
  END AS risk_band,

  -- Derived PD
  CASE
    WHEN (
      CASE WHEN cibil_individual_score >= 750 THEN 25
           WHEN cibil_individual_score >= 700 THEN 18
           WHEN cibil_individual_score >= 650 THEN 10
           WHEN cibil_individual_score >= 600 THEN 4
           ELSE 0 END
      +
      CASE WHEN dscr >= 2.0  THEN 25
           WHEN dscr >= 1.5  THEN 18
           WHEN dscr >= 1.25 THEN 12
           WHEN dscr >= 1.0  THEN 5
           ELSE 0 END
      +
      CASE WHEN debt_to_equity_ratio <= 1.0 THEN 15
           WHEN debt_to_equity_ratio <= 2.0 THEN 10
           WHEN debt_to_equity_ratio <= 4.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN current_ratio >= 2.0 THEN 15
           WHEN current_ratio >= 1.5 THEN 10
           WHEN current_ratio >= 1.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN business_age_years >= 10 THEN 10
           WHEN business_age_years >= 5  THEN 7
           WHEN business_age_years >= 2  THEN 3
           ELSE 0 END
      +
      CASE WHEN restructured_loan_flag = 'No' THEN 10
           ELSE 0 END
    ) >= 75 THEN 0.02
    WHEN (
      CASE WHEN cibil_individual_score >= 750 THEN 25
           WHEN cibil_individual_score >= 700 THEN 18
           WHEN cibil_individual_score >= 650 THEN 10
           WHEN cibil_individual_score >= 600 THEN 4
           ELSE 0 END
      +
      CASE WHEN dscr >= 2.0  THEN 25
           WHEN dscr >= 1.5  THEN 18
           WHEN dscr >= 1.25 THEN 12
           WHEN dscr >= 1.0  THEN 5
           ELSE 0 END
      +
      CASE WHEN debt_to_equity_ratio <= 1.0 THEN 15
           WHEN debt_to_equity_ratio <= 2.0 THEN 10
           WHEN debt_to_equity_ratio <= 4.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN current_ratio >= 2.0 THEN 15
           WHEN current_ratio >= 1.5 THEN 10
           WHEN current_ratio >= 1.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN business_age_years >= 10 THEN 10
           WHEN business_age_years >= 5  THEN 7
           WHEN business_age_years >= 2  THEN 3
           ELSE 0 END
      +
      CASE WHEN restructured_loan_flag = 'No' THEN 10
           ELSE 0 END
    ) >= 55 THEN 0.08
    WHEN (
      CASE WHEN cibil_individual_score >= 750 THEN 25
           WHEN cibil_individual_score >= 700 THEN 18
           WHEN cibil_individual_score >= 650 THEN 10
           WHEN cibil_individual_score >= 600 THEN 4
           ELSE 0 END
      +
      CASE WHEN dscr >= 2.0  THEN 25
           WHEN dscr >= 1.5  THEN 18
           WHEN dscr >= 1.25 THEN 12
           WHEN dscr >= 1.0  THEN 5
           ELSE 0 END
      +
      CASE WHEN debt_to_equity_ratio <= 1.0 THEN 15
           WHEN debt_to_equity_ratio <= 2.0 THEN 10
           WHEN debt_to_equity_ratio <= 4.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN current_ratio >= 2.0 THEN 15
           WHEN current_ratio >= 1.5 THEN 10
           WHEN current_ratio >= 1.0 THEN 5
           ELSE 0 END
      +
      CASE WHEN business_age_years >= 10 THEN 10
           WHEN business_age_years >= 5  THEN 7
           WHEN business_age_years >= 2  THEN 3
           ELSE 0 END
      +
      CASE WHEN restructured_loan_flag = 'No' THEN 10
           ELSE 0 END
    ) >= 35 THEN 0.22
    ELSE 0.55
  END AS derived_pd,

  -- Fixed LGD
  ROUND(
    GREATEST(
      0.10,
      LEAST(
        0.75,
        CASE collateral_type
          WHEN 'Property (Residential)'
            THEN GREATEST(0.10,
                 1 - LEAST(collateral_value_inr * 0.80
                 / NULLIF(outstanding_principal_inr,0), 0.90))
          WHEN 'Property (Commercial)'
            THEN GREATEST(0.12,
                 1 - LEAST(collateral_value_inr * 0.75
                 / NULLIF(outstanding_principal_inr,0), 0.88))
          WHEN 'FD / Bank Guarantee'
            THEN GREATEST(0.05,
                 1 - LEAST(collateral_value_inr * 0.95
                 / NULLIF(outstanding_principal_inr,0), 0.95))
          WHEN 'Gold'
            THEN GREATEST(0.08,
                 1 - LEAST(collateral_value_inr * 0.85
                 / NULLIF(outstanding_principal_inr,0), 0.92))
          WHEN 'Plant & Machinery'
            THEN GREATEST(0.20,
                 1 - LEAST(collateral_value_inr * 0.60
                 / NULLIF(outstanding_principal_inr,0), 0.80))
          WHEN 'Vehicles / Equipment'
            THEN GREATEST(0.22,
                 1 - LEAST(collateral_value_inr * 0.65
                 / NULLIF(outstanding_principal_inr,0), 0.78))
          WHEN 'Inventory'
            THEN GREATEST(0.30,
                 1 - LEAST(collateral_value_inr * 0.50
                 / NULLIF(outstanding_principal_inr,0), 0.70))
          WHEN 'Receivables'
            THEN GREATEST(0.28,
                 1 - LEAST(collateral_value_inr * 0.55
                 / NULLIF(outstanding_principal_inr,0), 0.72))
          WHEN 'Mixed Collateral'
            THEN GREATEST(0.20,
                 1 - LEAST(collateral_value_inr * 0.65
                 / NULLIF(outstanding_principal_inr,0), 0.80))
          WHEN 'Unsecured / CGTMSE'
            THEN 0.65
          ELSE 0.40
        END
      )
    )
  , 3) AS derived_lgd,

  -- EAD
  outstanding_principal_inr AS derived_ead

FROM v_loan_with_provision;

select * from v_loan_risk;


-- Step 5: Recreate v_loan_final with EL
CREATE VIEW v_loan_final AS
SELECT *,
  ROUND(
    derived_pd
    * derived_lgd
    * derived_ead
  , 0) AS expected_loss_inr
FROM v_loan_risk;

select * from v_loan_final;







