/*===========================================================================
  Study Lock-in - SAS library: design ACNU
  Active-comparator new-user cohort under target trial emulation.
  Mirrors r/designs/acnu.R step for step:
   Index date   first fill of exposure or comparator inside [study_start, study_end]
   New user     no fill of either drug in the washout_days before index
   Arm          drug filled on the index date; both drugs on that date -> excluded
   Follow-up    starts the day after index; time t = end date - index date
   ITT end      first of outcome, death, end of enrolment, data_end, followup_max_days
   PP end       ITT end, or earlier at discontinuation (last supply + grace_days)
                or the day before the first fill of the other arm's drug
   Outcome      first qualifying diagnosis after index, or death with a listed cause
   Competing    death from any other cause (competing_risk = death)
   Matching     greedy nearest neighbour on logit PS without replacement; treated
                by PS descending then pid; controls by logit then pid; at equal
                distance the higher logit wins; caliper = caliper_sd * SD(logit)
  Outputs: work._lk_att _lk_bal _lk_out _lk_est _lk_km _lk_hist _lk_summ _lk_terms
 ===========================================================================*/

%macro _lk_att;
  proc sql noprint; select count(*) into :_lk_n trimmed from work._lk_co; quit;
  data work._lk_a1;
    length label $400;
    step = &_lk_astep; label = symget('_lk_lab'); n = &_lk_n;
  run;
  proc append base=work._lk_att data=work._lk_a1; run;
  %let _lk_astep = %eval(&_lk_astep + 1);
%mend _lk_att;

/* rows of work._lk_dx matching code set &set (ICD-10 for vocab 10, ICD-9 for 9) */
%macro _lk_set_dx(set, out, wh=1);
  data work._lk_sp(keep=k vk);
    set work._lk_codes(where=(set = "&set" and kind in ('dx', 'dx9')));
    length k $32;
    k = code; vk = ifn(kind = 'dx', 10, 9);
  run;
  proc sql noprint; select coalesce(max(length(k)), 0) into :_lk_sl trimmed from work._lk_sp; quit;
  data &out(keep=pid date);
    if _n_ = 1 then do; declare hash h(dataset: 'work._lk_sp'); h.definekey('vk', 'k'); h.definedone(); end;
    length k $32;
    set work._lk_dx(where=(%unquote(&wh)));
    _m = 0;
    do _L = 1 to min(&_lk_sl, length(code));
      k = substr(code, 1, _L); vk = vocab;
      if h.find() = 0 then do; _m = 1; leave; end;
    end;
    if _m;
  run;
%mend _lk_set_dx;

/* rows of work._lk_rx whose code is in drug set &set */
%macro _lk_set_rx(set, out);
  data &out(keep=pid date);
    if _n_ = 1 then do;
      declare hash h(dataset: "work._lk_codes(where=(set = '&set' and kind = 'drug'))"); h.definekey('code'); h.definedone();
    end;
    set work._lk_rx;
    if h.find() = 0;
  run;
%mend _lk_set_rx;

%macro _lk_in_window(ev, win, out);
  proc sql;
    create table &out as select distinct c.pid from work._lk_co c, &ev e
      where c.pid = e.pid and (e.date - c.index) between %scan(&win, 1, %str( )) and %scan(&win, 2, %str( ))
      order by c.pid;
  quit;
%mend _lk_in_window;

%macro _lk_count_window(ev, win, out, var);
  proc sql;
    create table &out as select pid, count(*) as &var from
      (select distinct c.pid, e.date from work._lk_co c, &ev e
       where c.pid = e.pid and (e.date - c.index) between %scan(&win, 1, %str( )) and %scan(&win, 2, %str( )))
      group by pid order by pid;
  quit;
%mend _lk_count_window;

%macro _lk_km(in, days, out);
  %local nd;
  %let nd = %sysfunc(countw(&days, %str( )));
  proc sql;
    create table work._lk_kt as select t, sum(w) as wsum, sum(w * (st = 1)) as d1, sum(w * (st = 2)) as d2,
      count(*) as n, sum(st = 1) as e from &in group by t order by t descending;
  quit;
  data work._lk_kt; set work._lk_kt; cw + wsum; cn + n; atw = cw; atn = cn; run;
  proc sort data=work._lk_kt; by t; run;
  data &out(keep=day n_risk cum_events risk_km cif);
    array DD[&nd] _temporary_ (&days);
    array s1D[&nd] _temporary_; array cfD[&nd] _temporary_; array nrD[&nd] _temporary_; array ceD[&nd] _temporary_;
    do j = 1 to &nd; s1D[j] = 1; cfD[j] = 0; nrD[j] = .; ceD[j] = 0; end;
    S = 1; S1 = 1; CIF = 0; cumE = 0;
    do until (eof);
      set work._lk_kt end=eof;
      do j = 1 to &nd; if missing(nrD[j]) and t >= DD[j] then nrD[j] = atn; end;
      if d1 + d2 > 0 then do;
        CIF = CIF + S * d1 / atw;
        S = S * (1 - (d1 + d2) / atw);
        S1 = S1 * (1 - d1 / atw);
      end;
      cumE + e;
      do j = 1 to &nd; if t <= DD[j] then do; s1D[j] = S1; cfD[j] = CIF; ceD[j] = cumE; end; end;
    end;
    do j = 1 to &nd;
      day = DD[j]; n_risk = coalesce(nrD[j], 0); cum_events = ceD[j]; risk_km = 1 - s1D[j]; cif = cfD[j];
      output;
    end;
    stop;
  run;
%mend _lk_km;

%macro lk_design_acnu;
  %local ss se dend wo grace fmax nex ncov k nm ty x pri methods nmeth m mn a an nan arm terms classv wh;
  %if &LK_FAIL %then %return;
  %let ss = %sysfunc(inputn(&C_study_start, yymmdd10.));
  %let se = %sysfunc(inputn(&C_study_end, yymmdd10.));
  %let dend = %sysfunc(inputn(&C_data_end, yymmdd10.));
  %let wo = &C_washout_days; %let grace = &C_grace_days; %let fmax = &C_followup_max_days;
  %global _lk_astep _lk_lab;
  %let _lk_astep = 0;
  proc datasets lib=work nolist nowarn; delete _lk_att; quit;

  %lk_fault(cohort);
  data work._lk_arm;
    if _n_ = 1 then do;
      declare hash e(dataset: "work._lk_codes(where=(set = 'exposure' and kind = 'drug'))"); e.definekey('code'); e.definedone();
      declare hash c(dataset: "work._lk_codes(where=(set = 'comparator' and kind = 'drug'))"); c.definekey('code'); c.definedone();
    end;
    set work._lk_rx;
    isE = (e.find() = 0); isC = (c.find() = 0);
    if isE or isC;
  run;
  /* every setting reveals earlier use; dispensings (O) give the index date and episodes */
  data work._lk_armo; set work._lk_arm(where=(setting = 'O')); run;
  proc sql;
    create table work._lk_co as select pid, min(date) as index from work._lk_armo
      where date between &ss and &se group by pid order by pid;
  quit;
  %let _lk_lab = Filled %superq(C_exposure_label) or %superq(C_comparator_label) in the study period;
  %_lk_att;
  proc sql;
    create table work._lk_prev as select distinct a.pid from work._lk_arm a, work._lk_co c
      where a.pid = c.pid and a.date >= c.index - &wo and a.date < c.index;
    delete from work._lk_co where pid in (select pid from work._lk_prev);
  quit;
  %if &wo >= 36500 %then %let _lk_lab = No earlier use of either drug;
  %else %let _lk_lab = No use of either drug in the &wo days before;
  %_lk_att;
  proc sql;
    create table work._lk_onidx as select a.pid, max(a.isE) as e1, max(a.isC) as c1 from work._lk_armo a, work._lk_co c
      where a.pid = c.pid and a.date = c.index group by a.pid;
    create table work._lk_co2 as select c.pid, c.index, o.e1 as treat from work._lk_co c, work._lk_onidx o
      where c.pid = o.pid and not (o.e1 = 1 and o.c1 = 1) order by c.pid;
  quit;
  data work._lk_co; set work._lk_co2; run;
  %let _lk_lab = Started one drug, not both, on the index date;
  %_lk_att;
  data work._lk_co;
    merge work._lk_co(in=a) work._lk_person;
    by pid;
    if a;
    age = year(index) - birth_year;
    if not missing(age) and &C_age_min <= age <= &C_age_max;
  run;
  %let _lk_lab = Aged &C_age_min to &C_age_max at index;
  %_lk_att;
  %if &C_sex ne both %then %do;
    data work._lk_co; set work._lk_co; if sex = %if &C_sex = male %then 1; %else 2;; run;
  %end;
  %let _lk_lab = Sex: &C_sex;
  %_lk_att;
  data work._lk_co;
    set work._lk_co;
    if not missing(obs_start) and not missing(obs_end) and obs_start <= index - &C_min_enroll_days;
  run;
  %let _lk_lab = Enrolled at least &C_min_enroll_days days before index;
  %_lk_att;

  %_lk_set_dx(indication, work._lk_ev);
  %_lk_in_window(work._lk_ev, &C_indication_window, work._lk_keep);
  proc sql; delete from work._lk_co where pid not in (select pid from work._lk_keep); quit;
  %let _lk_lab = %superq(C_indication_label) recorded;
  %_lk_att;

  %let nex = %lk_nwords(&C_exclusions);
  %do k = 1 %to &nex;
    %let x = %scan(&C_exclusions, &k, %str( ));
    %_lk_set_dx(excl.&x, work._lk_ev);
    %_lk_in_window(work._lk_ev, &&C_excl_&x._window, work._lk_drop);
    proc sql; delete from work._lk_co where pid in (select pid from work._lk_drop); quit;
    %let _lk_lab = No %superq(C_excl_&x._label);
    %_lk_att;
  %end;

  %let wh = 1;
  %if &C_outcome_setting = inpatient %then %let wh = &wh and setting = 'I';
  %if &C_outcome_position = primary %then %let wh = &wh and primary = 1;
  %_lk_set_dx(outcome, work._lk_od, wh=%superq(wh));
  %let pri = &C_outcome_exclude_prior_days;
  %if &pri > 0 %then %do;
    %_lk_in_window(work._lk_od, -&pri 0, work._lk_drop);
    proc sql; delete from work._lk_co where pid in (select pid from work._lk_drop); quit;
    %let _lk_lab = No %superq(C_outcome_label) in the &pri days before;
    %_lk_att;
  %end;

  /* follow-up */
  proc sql;
    create table work._lk_dxo as select o.pid, min(o.date) as dx_out from work._lk_od o, work._lk_co c
      where o.pid = c.pid and o.date > c.index group by o.pid order by o.pid;
  quit;
  data work._lk_co;
    merge work._lk_co(in=a) work._lk_dxo;
    by pid;
    if a;
    length _p $32;
    dth_out = 0;
    if not missing(death_date) and death_cause ne '' then do _i = 1 to countw("&C_outcome_death_icd10", ' ');
      _p = upcase(compress(scan("&C_outcome_death_icd10", _i, ' '), '. '));
      if length(strip(death_cause)) >= length(strip(_p)) and substr(death_cause, 1, length(strip(_p))) = strip(_p) then dth_out = 1;
    end;
    death_out = ifn(dth_out = 1, death_date, .);
    end_admin = min(obs_end, &dend, index + &fmax);
    oc = min(dx_out, death_out);
    if not missing(oc) and oc > end_admin then oc = .;
    dd = death_date; if not missing(dd) and dd > end_admin then dd = .;
    itt_end = min(oc, dd, end_admin);
    if not missing(oc) and oc = itt_end then st_itt = 1;
    else if not missing(dd) and dd = itt_end and "&C_competing_risk" = "death" then st_itt = 2;
    else st_itt = 0;
    t_itt = itt_end - index;
    if t_itt >= 1;
    drop _p _i;
  run;
  %let _lk_lab = At least one day of follow-up;
  %_lk_att;

  /* per-protocol censoring */
  proc sql;
    create table work._lk_own as select a.pid, a.date, a.days, a.isE, a.isC, c.index, c.treat
      from work._lk_armo a, work._lk_co c where a.pid = c.pid;
  quit;
  data work._lk_oth(keep=pid date) work._lk_own2(keep=pid date days);
    set work._lk_own;
    if date > index and ((treat = 1 and isC) or (treat = 0 and isE)) then output work._lk_oth;
    if date >= index and ((treat = 1 and isE) or (treat = 0 and isC)) then output work._lk_own2;
  run;
  proc sort data=work._lk_own2; by pid date descending days; run;
  data work._lk_disc(keep=pid disc);
    set work._lk_own2;
    by pid;
    retain ep_end stopped;
    if first.pid then do; ep_end = date + days - 1; stopped = 0; end;
    else if not stopped then do;
      if date <= ep_end + &grace + 1 then ep_end = max(ep_end, date + days - 1); else stopped = 1;
    end;
    if last.pid then do; disc = ep_end + &grace; output; end;
  run;
  proc sql; create table work._lk_sw as select pid, min(date) as sw from work._lk_oth group by pid order by pid; quit;
  data work._lk_co;
    merge work._lk_co(in=a) work._lk_disc work._lk_sw;
    by pid;
    if a;
    if not missing(sw) then sw1 = sw - 1; else sw1 = .;
    cens = min(disc, sw1);
    pp_end = min(itt_end, cens);
    if pp_end < itt_end then st_pp = 0; else st_pp = st_itt;
    t_pp = pp_end - index;
    if t_pp < 0.5 then t_pp = 0.5;
  run;
  %lk_check(cohort);
  %if &LK_FAIL %then %return;

  /* covariates */
  %lk_fault(covariates);
  %let ncov = %lk_nwords(&C_covariates);
  data work._lk_X; set work._lk_co(keep=pid treat index age sex); run;
  %do k = 1 %to &ncov;
    %let nm = %scan(&C_covariates, &k, %str( ));
    %let ty = &&C_cov_&nm._type;
    %if &ty = age %then %do; data work._lk_X; set work._lk_X; x_&nm = age; run; %end;
    %else %if &ty = male %then %do; data work._lk_X; set work._lk_X; x_&nm = (sex = 1); run; %end;
    %else %if &ty = index_year %then %do; data work._lk_X; set work._lk_X; x_&nm = year(index); run; %end;
    %else %if &ty = dx or &ty = drug %then %do;
      %if &ty = dx %then %_lk_set_dx(cov.&nm, work._lk_ev);
      %else %_lk_set_rx(cov.&nm, work._lk_ev);
      %_lk_in_window(work._lk_ev, &&C_cov_&nm._window, work._lk_keep);
      data work._lk_X; merge work._lk_X(in=a) work._lk_keep(in=b); by pid; if a; x_&nm = b; run;
    %end;
    %else %do;
      data work._lk_vv; set work._lk_visit(where=(setting = %if &ty = n_op_visits %then 'O'; %else 'I';)); run;
      %_lk_count_window(work._lk_vv, &&C_cov_&nm._window, work._lk_keep, _cnt);
      data work._lk_X; merge work._lk_X(in=a) work._lk_keep; by pid; if a;
        %if &ty = any_ip_admission %then %do; x_&nm = (coalesce(_cnt, 0) > 0); %end;
        %else %do; x_&nm = coalesce(_cnt, 0); %end;
        drop _cnt; run;
    %end;
  %end;
  %lk_check(covariates);
  %if &LK_FAIL %then %return;

  /* propensity score */
  %lk_fault(ps);
  %let terms = ;
  %let classv = ;
  data work._lk_terms; length covariate $32 used 8; stop; run;
  %do k = 1 %to &ncov;
    %let nm = %scan(&C_covariates, &k, %str( ));
    %let ty = &&C_cov_&nm._type;
    proc sql noprint;
      %if &ty = index_year %then select (count(distinct x_&nm) > 1) into :_lk_ok trimmed from work._lk_X;
      %else select (var(x_&nm) > 0) into :_lk_ok trimmed from work._lk_X;;
    quit;
    %if &_lk_ok = 1 %then %do;
      %let terms = &terms x_&nm;
      %if &ty = index_year %then %let classv = &classv x_&nm;
    %end;
    data work._lk_t1; length covariate $32; covariate = "&nm"; used = &_lk_ok; run;
    proc append base=work._lk_terms data=work._lk_t1; run;
  %end;
  ods output ConvergenceStatus=work._lk_conv;
  proc logistic data=work._lk_X;
    %if %length(&classv) %then %do; class &classv / param=ref ref=first; %end;
    model treat(event='1') = &terms / technique=newton gconv=1e-12 maxiter=200;
    output out=work._lk_ps p=ps;
  run;
  %lk_check(ps);
  %if &LK_FAIL %then %return;
  data work._lk_ps; set work._lk_ps; lps = log(ps / (1 - ps)); run;
  proc sort data=work._lk_ps; by pid; run;
  proc rank data=work._lk_ps out=work._lk_rk ties=mean; var ps; ranks rk; run;
  proc sql noprint;
    create table work._lk_summ (name char(32), value num);
    insert into work._lk_summ
      select 'ps_converged', (status = 0) from work._lk_conv;
    insert into work._lk_summ
      select 'c_statistic', (sum(case when treat = 1 then rk else 0 end) - sum(treat) * (sum(treat) + 1) / 2) / (sum(treat) * sum(1 - treat))
      from work._lk_rk;
    insert into work._lk_summ select 'ps_mean1', mean(ps) from work._lk_ps where treat = 1;
    insert into work._lk_summ select 'ps_mean0', mean(ps) from work._lk_ps where treat = 0;
    create table work._lk_hist as select b as bin, sum(treat = 1) as n1, sum(treat = 0) as n0
      from (select treat, min(floorz(ps * 20), 19) as b from work._lk_ps) group by b;
  quit;
  data work._lk_hb; do bin = 0 to 19; output; end; run;
  data work._lk_hist(keep=bin_lo bin_hi n1 n0);
    merge work._lk_hb work._lk_hist; by bin;
    bin_lo = bin / 20; bin_hi = (bin + 1) / 20; n1 = coalesce(n1, 0); n0 = coalesce(n0, 0);
  run;

  %let methods = crude;
  %if %index(&C_ps_methods, match) %then %let methods = &methods match;
  %if %index(&C_ps_methods, iptw) %then %let methods = &methods iptw;
  data work._lk_W; set work._lk_ps(keep=pid treat ps lps); w_crude = 1; cl_crude = pid; run;
  %if %index(&methods, match) %then %do;
    proc sql;
      create table work._lk_cal as select &C_ps_caliper_sd * std(lps) as cal from work._lk_ps;
      select count(*) into :_lk_nc trimmed from work._lk_ps where treat = 0;
      select count(*) into :_lk_nt trimmed from work._lk_ps where treat = 1;
    quit;
    data work._lk_ctl; set work._lk_ps(where=(treat = 0) keep=pid lps treat); run;
    proc sort data=work._lk_ctl; by lps pid; run;
    data work._lk_trt; set work._lk_ps(where=(treat = 1) keep=pid ps lps treat); run;
    proc sort data=work._lk_trt; by descending ps pid; run;
    data work._lk_mset(keep=pid set_id);
      set work._lk_cal;
      length pid set_id $64;
      array cl[&_lk_nc] _temporary_; array cp[&_lk_nc] $64 _temporary_;
      array used[&_lk_nc] _temporary_; array rgt[&_lk_nc] _temporary_; array lft[&_lk_nc] _temporary_;
      array tl[&_lk_nt] _temporary_; array tp[&_lk_nt] $64 _temporary_; array alive[&_lk_nt] _temporary_; array mt[&_lk_nt] _temporary_;
      m = &_lk_nc;
      do i = 1 to m; set work._lk_ctl(rename=(pid = _cp lps = _cl)) point=i; cl[i] = _cl; cp[i] = _cp; used[i] = 0; rgt[i] = i; lft[i] = i; end;
      do i = 1 to &_lk_nt; set work._lk_trt(rename=(pid = _tp lps = _tl)) point=i; tl[i] = _tl; tp[i] = _tp; alive[i] = 1; mt[i] = 0; end;
      do pass = 1 to &C_ps_match_ratio;
        do a = 1 to &_lk_nt;
          if alive[a] then do;
            t = tl[a];
            lo = 1; hi = m + 1;
            do while (lo < hi); mid = floor((lo + hi) / 2); if cl[mid] < t then lo = mid + 1; else hi = mid; end;
            p = lo;
            r = p;
            do while (r <= m); if not used[r] then leave; r = rgt[r]; end;
            kk = p;
            do while (kk <= m); if not used[kk] or rgt[kk] = r then leave; nx = rgt[kk]; rgt[kk] = r; kk = nx; end;
            l = p - 1;
            do while (l >= 1); if not used[l] then leave; l = lft[l]; end;
            kk = p - 1;
            do while (kk >= 1); if not used[kk] or lft[kk] = l then leave; nx = lft[kk]; lft[kk] = l; kk = nx; end;
            dr = .; dl = .;
            if r <= m then dr = cl[r] - t;
            if l >= 1 then dl = t - cl[l];
            j = 0; d = .;
            if not missing(dr) and (missing(dl) or dr <= dl) then do; j = r; d = dr; end;
            else if not missing(dl) then do; j = l; d = dl; end;
            if j > 0 and d <= cal then do;
              used[j] = 1; rgt[j] = j + 1; lft[j] = j - 1;
              pid = cp[j]; set_id = tp[a]; output;
              if mt[a] = 0 then do; mt[a] = 1; pid = tp[a]; set_id = tp[a]; output; end;
            end;
            else if pass = 1 then alive[a] = 0;
          end;
        end;
      end;
      stop;
    run;
    proc sql;
      create table work._lk_mw as select m.pid, m.set_id, case when p.treat = 1 then 1 else 1 / k.nc end as w_match
        from work._lk_mset m, work._lk_ps p,
             (select set_id, count(*) - 1 as nc from work._lk_mset group by set_id) k
        where m.pid = p.pid and m.set_id = k.set_id order by m.pid;
      insert into work._lk_summ select 'match_caliper_logit', cal from work._lk_cal;
      insert into work._lk_summ select 'match_n1', count(*) from work._lk_mw m, work._lk_ps p where m.pid = p.pid and p.treat = 1;
      insert into work._lk_summ select 'match_n0', count(*) from work._lk_mw m, work._lk_ps p where m.pid = p.pid and p.treat = 0;
      insert into work._lk_summ select 'match_unmatched1', count(*) from work._lk_ps where treat = 1 and pid not in (select pid from work._lk_mw);
    quit;
    data work._lk_W; merge work._lk_W(in=a) work._lk_mw(rename=(set_id = cl_match)); by pid; if a; run;
  %end;
  %if %index(&methods, iptw) %then %do;
    proc sql; create table work._lk_pm as select mean(treat) as p1 from work._lk_ps; quit;
    data work._lk_W;
      if _n_ = 1 then set work._lk_pm;
      set work._lk_W;
      %if &C_ps_iptw_weights = ate %then %do; w_iptw = ifn(treat = 1, 1 / ps, 1 / (1 - ps)); %end;
      %else %if &C_ps_iptw_weights = att %then %do; w_iptw = ifn(treat = 1, 1, ps / (1 - ps)); %end;
      %else %do; w_iptw = ifn(treat = 1, 1 - ps, ps); %end;
      %if &C_ps_iptw_weights = ate and &C_ps_iptw_stabilize = yes %then %do; w_iptw = w_iptw * ifn(treat = 1, p1, 1 - p1); %end;
      cl_iptw = pid;
      drop p1;
    run;
    %if %sysevalf(&C_ps_iptw_truncate_pct > 0) %then %do;
      proc sort data=work._lk_W(keep=w_iptw) out=work._lk_ws; by w_iptw; run;
      data work._lk_wq(keep=lo hi);
        q = &C_ps_iptw_truncate_pct / 100;
        nlo = max(1, ceilz(q * nn)); nhi = max(1, ceilz((1 - q) * nn));
        set work._lk_ws(rename=(w_iptw = lo)) point=nlo nobs=nn;
        set work._lk_ws(rename=(w_iptw = hi)) point=nhi;
        output; stop;
      run;
      data work._lk_W; if _n_ = 1 then set work._lk_wq; set work._lk_W; w_iptw = min(max(w_iptw, lo), hi); drop lo hi; run;
    %end;
    proc sql;
      insert into work._lk_summ select 'iptw_ess1', sum(w_iptw)**2 / sum(w_iptw**2) from work._lk_W where treat = 1;
      insert into work._lk_summ select 'iptw_ess0', sum(w_iptw)**2 / sum(w_iptw**2) from work._lk_W where treat = 0;
      insert into work._lk_summ select 'iptw_mean_w1', mean(w_iptw) from work._lk_W where treat = 1;
      insert into work._lk_summ select 'iptw_mean_w0', mean(w_iptw) from work._lk_W where treat = 0;
    quit;
  %end;
  %lk_check(ps);
  %if &LK_FAIL %then %return;

  /* balance */
  %lk_fault(balance);
  proc sql noprint; select distinct x_index_year into :_lk_years separated by ' ' from work._lk_X; quit;
  data work._lk_long(keep=mo ko method covariate level kind treat w x);
    merge work._lk_W work._lk_X(drop=treat index age sex);
    by pid;
    length method $8 covariate $32 level $16 kind $12;
    %let nmeth = %lk_nwords(&methods);
    %do m = 1 %to &nmeth;
      %let mn = %scan(&methods, &m, %str( ));
      if not missing(w_&mn) then do;
        method = "&mn"; mo = &m; w = w_&mn;
        %do k = 1 %to &ncov;
          %let nm = %scan(&C_covariates, &k, %str( ));
          %let ty = &&C_cov_&nm._type;
          covariate = "&nm"; ko = &k;
          %if &ty = index_year %then %do;
            %do a = 1 %to %lk_nwords(&_lk_years);
              level = "%scan(&_lk_years, &a, %str( ))"; kind = 'binary'; x = (x_&nm = %scan(&_lk_years, &a, %str( ))); output;
            %end;
          %end;
          %else %if &ty = age or &ty = n_op_visits or &ty = n_ip_admissions %then %do;
            level = ''; kind = 'continuous'; x = x_&nm; output;
          %end;
          %else %do; level = ''; kind = 'binary'; x = x_&nm; output; %end;
        %end;
      end;
    %end;
  run;
  proc sql;
    /* Exact support guard; R reference and SQL surrogate verified, SAS runtime regression required before site use. */
    create table work._lk_b0 as select mo, ko, method, covariate, level, kind, treat,
      count(*) as n_arm, sum(x) as cnt, sum(w) as sw, sum(w*x) as wx,
      min(case when w > 0 then x else . end) as xmin,
      max(case when w > 0 then x else . end) as xmax,
      sum(case when missing(w) or missing(x) or w < 0 then 1 else 0 end) as bad
      from work._lk_long group by mo, ko, method, covariate, level, kind, treat;
    create table work._lk_b1 as select mo, ko, method, covariate, level, kind, treat, n_arm, cnt, sw,
      case when bad > 0 or missing(sw) or sw <= 0 then .
           when xmin = xmax and not missing(xmin) then xmin
           when kind = 'binary' and (wx/sw <= 0 or wx/sw >= 1) then .
           else wx/sw end as mean,
      case when bad = 0 and sw > 0 and not missing(xmin) and xmin = xmax then 1 else 0 end as constant
      from work._lk_b0;
    create table work._lk_b2 as select b.*,
      case when missing(b.mean) then . when b.constant = 1 then 0
           else sum(l.w * (l.x - b.mean)**2) / sum(l.w) end as var
      from work._lk_long l, work._lk_b1 b
      where l.mo = b.mo and l.ko = b.ko and l.level = b.level and l.treat = b.treat
      group by b.mo, b.ko, b.method, b.covariate, b.level, b.kind, b.treat, b.n_arm, b.cnt, b.sw, b.mean, b.constant;
    create table work._lk_bal as
      select a.method, a.covariate, a.level, a.kind,
             case when a.kind = 'binary' then a.cnt else . end as n1, case when a.kind = 'binary' then b.cnt else . end as n0,
             a.n_arm as arm_n1, b.n_arm as arm_n0,
             case when a.kind = 'binary' then 100 * a.mean else a.mean end as value1,
             case when a.kind = 'binary' then 100 * b.mean else b.mean end as value0,
             case when a.kind = 'binary' or (a.constant=0 and a.var<=0) then . else sqrt(a.var) end as sd1,
             case when a.kind = 'binary' or (b.constant=0 and b.var<=0) then . else sqrt(b.var) end as sd0,
             case when missing(a.mean) or missing(b.mean) then .
                  when a.kind = 'binary' then
                    case when (a.mean * (1 - a.mean) + b.mean * (1 - b.mean)) / 2 > 0
                         then (a.mean - b.mean) / sqrt((a.mean * (1 - a.mean) + b.mean * (1 - b.mean)) / 2)
                         when (a.mean * (1 - a.mean) + b.mean * (1 - b.mean)) / 2 = 0 and a.mean = b.mean and a.constant=1 and b.constant=1 then 0
                         else . end
                  else case when missing(a.var) or missing(b.var) or (a.constant=0 and a.var<=0) or (b.constant=0 and b.var<=0) then .
                            when (a.var + b.var) / 2 > 0 then (a.mean - b.mean) / sqrt((a.var + b.var) / 2)
                            when (a.var + b.var) / 2 = 0 and a.mean = b.mean and a.constant=1 and b.constant=1 then 0
                            else . end
             end as smd, a.mo, a.ko
      from work._lk_b2 a, work._lk_b2 b
      where a.mo = b.mo and a.ko = b.ko and a.level = b.level and a.treat = 1 and b.treat = 0
      order by a.mo, a.ko, a.level;
  quit;
  data work._lk_bal; set work._lk_bal; drop mo ko; run;
  %lk_check(balance);
  %if &LK_FAIL %then %return;

  /* outcomes */
  %lk_fault(outcome);
  proc datasets lib=work nolist nowarn; delete _lk_out _lk_est _lk_km; quit;
  data work._lk_T; merge work._lk_W work._lk_co(keep=pid t_itt st_itt t_pp st_pp); by pid; run;
  %let nan = %lk_nwords(&C_estimands);
  %do a = 1 %to &nan;
    %let an = %scan(&C_estimands, &a, %str( ));
    %do m = 1 %to &nmeth;
      %let mn = %scan(&methods, &m, %str( ));
      data work._lk_an(keep=t st ev treat w cl);
        set work._lk_T(where=(not missing(w_&mn)));
        length cl $64;
        t = t_%lowcase(&an); st = st_%lowcase(&an); ev = (st = 1); w = w_&mn; cl = cl_&mn;
      run;
      proc sql;
        create table work._lk_o1 as select "&an" as analysis length=4, "&mn" as method length=8, treat as arm,
          count(*) as n, sum(ev) as events, sum(t) / 365.25 as person_years, 1000 * sum(ev) / (sum(t) / 365.25) as ir_per_1000py
          from work._lk_an group by treat order by treat descending;
        select coalesce(sum(ev * (treat = 1)), 0), coalesce(sum(ev * (treat = 0)), 0) into :_lk_e1 trimmed, :_lk_e0 trimmed from work._lk_an;
      quit;
      proc append base=work._lk_out data=work._lk_o1 force; run;
      %if &_lk_e1 > 0 and &_lk_e0 > 0 %then %do;
        ods output ParameterEstimates=work._lk_pe;
        %if &mn = crude %then %do;
          proc phreg data=work._lk_an; model t * ev(0) = treat / ties=efron; run;
        %end;
        %else %do;
          proc phreg data=work._lk_an covs(aggregate); model t * ev(0) = treat / ties=efron; weight w; id cl; run;
        %end;
        data work._lk_e1(keep=analysis method hr lcl ucl log_hr se p events1 events0);
          length analysis $4 method $8;
          set work._lk_pe;
          analysis = "&an"; method = "&mn";
          z = 1.959963984540054;
          log_hr = Estimate; se = StdErr;
          hr = exp(log_hr); lcl = exp(log_hr - z * se); ucl = exp(log_hr + z * se);
          p = 2 * (1 - probnorm(abs(log_hr / se)));
          events1 = &_lk_e1; events0 = &_lk_e0;
        run;
      %end;
      %else %do;
        data work._lk_e1;
          length analysis $4 method $8;
          analysis = "&an"; method = "&mn"; hr = .; lcl = .; ucl = .; log_hr = .; se = .; p = .;
          events1 = &_lk_e1; events0 = &_lk_e0;
        run;
      %end;
      proc append base=work._lk_est data=work._lk_e1 force; run;
      %do arm = 1 %to 0 %by -1;
        data work._lk_aa; set work._lk_an(where=(treat = &arm)); run;
        %_lk_km(work._lk_aa, &C_km_days, work._lk_k1);
        data work._lk_k1; length analysis $4 method $8; set work._lk_k1; analysis = "&an"; method = "&mn"; arm = &arm; run;
        proc append base=work._lk_km data=work._lk_k1 force; run;
      %end;
    %end;
  %end;
  data work._lk_km; retain analysis method arm day n_risk cum_events risk_km cif; set work._lk_km; run;
  data work._lk_est; retain analysis method hr lcl ucl log_hr se p events1 events0; set work._lk_est; run;
  proc sql noprint;
    select count(*), sum(treat = 1), sum(treat = 0) into :_lk_cn trimmed, :_lk_cn1 trimmed, :_lk_cn0 trimmed from work._lk_co;
  quit;
  data work._lk_counts; length name $32; name = 'n'; value = &_lk_cn; output; name = 'n1'; value = &_lk_cn1; output;
    name = 'n0'; value = &_lk_cn0; output; run;
  %lk_check(outcome);
%mend lk_design_acnu;

