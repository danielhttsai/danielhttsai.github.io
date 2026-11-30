/* Test harness only (not part of a package): load the synthetic CSV files
   from make_synthetic.R into SAS libraries, with the variable types and
   lengths of the NHIRD data dictionary (current layout) and SAS dates for OMOP.
   Run: sas -sysin import_synthetic.sas -sysparm "<data folder with nhird/ and omop/>" */
%let D = %superq(SYSPARM);
options dlcreatedir;
libname nhird "&D/sas_nhird";
libname cdm "&D/sas_omop";
options nodlcreatedir;

%macro rd(lib, name, file, len, inp);
  data &lib..&name;
    infile "&D/&file" dsd firstobs=2 lrecl=4000 truncover;
    length &len;
    input &inp;
  run;
%mend rd;

%rd(nhird, H_NHI_OPDTE, nhird/H_NHI_OPDTE.csv,
    HOSP_ID $20 APPL_TYPE $1 APPL_DATE $16 CASE_TYPE $2 FUNC_DATE $16 ID $20 ICD9CM_CODE ICD9CM_CODE1 ICD9CM_CODE2 $9 ID_S $1,
    HOSP_ID FEE_YM APPL_TYPE APPL_DATE CASE_TYPE SEQ_NO FUNC_DATE ID ICD9CM_CODE ICD9CM_CODE1 ICD9CM_CODE2 DRUG_DAYS ID_S);
%rd(nhird, H_NHI_OPDTO, nhird/H_NHI_OPDTO.csv,
    HOSP_ID $20 APPL_TYPE $1 APPL_DATE $16 CASE_TYPE $2 ORDER_TYPE $1 ORDER_CODE $12,
    HOSP_ID FEE_YM APPL_TYPE APPL_DATE CASE_TYPE SEQ_NO ORDER_SEQ_NO ORDER_TYPE ORDER_CODE ORDER_DRUG_DAY DRUG_NUM);
%rd(nhird, H_NHI_IPDTE, nhird/H_NHI_IPDTE.csv,
    HOSP_ID $20 APPL_TYPE $1 APPL_DATE $16 CASE_TYPE $2 ID $20 IN_DATE $16 ICD9CM_CODE ICD9CM_CODE1-ICD9CM_CODE4 $9 ID_S $1,
    HOSP_ID FEE_YM APPL_TYPE APPL_DATE CASE_TYPE SEQ_NO ID IN_DATE ICD9CM_CODE ICD9CM_CODE1 ICD9CM_CODE2 ICD9CM_CODE3 ICD9CM_CODE4 ID_S);
%rd(nhird, H_NHI_DRUGE, nhird/H_NHI_DRUGE.csv,
    HOSP_ID $20 APPL_TYPE $1 APPL_DATE $16 CASE_TYPE $1 FUNC_DATE $16 ID $20,
    HOSP_ID FEE_YM APPL_TYPE APPL_DATE CASE_TYPE SEQ_NO FUNC_DATE ID DRUG_DAYS);
%rd(nhird, H_NHI_DRUGO, nhird/H_NHI_DRUGO.csv,
    APPL_TYPE $1 APPL_DATE $8 CASE_TYPE $1 HOSP_ID $20 ORDER_CODE $12 ORDER_TYPE $1,
    FEE_YM APPL_TYPE APPL_DATE CASE_TYPE SEQ_NO HOSP_ID ORDER_CODE DRUG_NUM ORDER_SEQ_NO ORDER_TYPE);
%rd(nhird, H_NHI_ENROL, nhird/H_NHI_ENROL.csv, ID $20 ID_S $1 ID_BIRTH_Y $4, PREM_YM ID ID_S ID_BIRTH_Y);
%rd(nhird, H_OST_DEATH, nhird/H_OST_DEATH.csv, ID $20 SEX $1 D_DATE $8 ICD10 $4, ID SEX D_DATE ICD10);

%rd(cdm, person, omop/person.csv, person_id 8, person_id gender_concept_id year_of_birth);
%rd(cdm, observation_period, omop/observation_period.csv, observation_period_id 8,
    observation_period_id person_id observation_period_start_date :yymmdd10. observation_period_end_date :yymmdd10.);
%rd(cdm, visit_occurrence, omop/visit_occurrence.csv, visit_occurrence_id 8,
    visit_occurrence_id person_id visit_concept_id visit_start_date :yymmdd10.);
%rd(cdm, condition_occurrence, omop/condition_occurrence.csv, condition_source_value $50,
    person_id condition_start_date :yymmdd10. condition_source_value condition_status_concept_id visit_occurrence_id
    condition_source_concept_id condition_occurrence_id condition_concept_id);
%rd(cdm, drug_exposure, omop/drug_exposure.csv, drug_exposure_id 8,
    drug_exposure_id person_id drug_concept_id drug_exposure_start_date :yymmdd10. drug_exposure_end_date :yymmdd10. days_supply);
%rd(cdm, death, omop/death.csv, cause_source_value $50, person_id death_date :yymmdd10. cause_source_value);
%rd(cdm, concept, omop/concept.csv, concept_code $50 vocabulary_id $20 concept_class_id $20,
    concept_id concept_code vocabulary_id concept_class_id);
%rd(cdm, concept_ancestor, omop/concept_ancestor.csv, ancestor_concept_id 8, ancestor_concept_id descendant_concept_id);
