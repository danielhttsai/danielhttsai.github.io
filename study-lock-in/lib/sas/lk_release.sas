/*===========================================================================
  Study Lock-in - SAS library: release filter
  Local candidate outputs pass through %lk_release: aggregate
  tables only, every count between 1 and min_cell - 1 suppressed, together
  with linked ACNU checks; not a certification of disclosure safety.
   attrition  a step that removes 1..k-1 people is merged with the next step
              (the last such step with the one before)
   baseline   a covariate count is suppressed when it, or its complement in
              that arm, is 1..k-1; its percentage goes with it
   outcomes   events 1..k-1 -> events and incidence rate suppressed;
              arm size 1..k-1 -> the whole row suppressed
   estimates  a hazard ratio is released only when both arms have >= k events
   km         a time point is suppressed when the number at risk or the
              cumulative events are 1..k-1
   ps_hist    bin counts 1..k-1 suppressed
   dq         failing-row counts 1..k-1 suppressed with their percentage
  Output datasets: work._r_att _r_bal _r_out _r_est _r_km _r_hist _r_summ
  _r_counts _r_dq; macro variable LK_NSUP = cells suppressed.
 ===========================================================================*/

%global LK_NSUP LK_DQ_NSUP;

%macro _lk_assert(ds, fields);
  %local j f;
  %do j = 1 %to %sysfunc(countw(&fields, %str( )));
    %let f = %scan(&fields, &j, %str( ));
    proc sql noprint; select count(*) into :_lk_c trimmed from &ds where &f > 0 and &f < &_lk_k; quit;
    %if &_lk_c > 0 %then %let _lk_bad = &ds..&f;
  %end;
%mend _lk_assert;

%macro lk_release(k=);
  %global _lk_k _lk_bad;
  %let _lk_k = &k;
  %local i n f t;
  %if &LK_FAIL %then %return;
  %let LK_NSUP = 0;
  data work._r_att(keep=step label n excluded);
    length label $2000;
    array an[500] _temporary_; array al[500] $2000 _temporary_;
    do i = 1 to nn; set work._lk_att(rename=(label = _lab n = _n)) point=i nobs=nn; an[i] = _n; al[i] = _lab; end;
    cnt = nn;
    done = 0;
    do while (not done);
      done = 1;
      do i = 2 to cnt;
        ex = an[i - 1] - an[i];
        if 0 < ex < &k then do;
          if i < cnt then do;
            al[i + 1] = strip(al[i]) || '; ' || strip(al[i + 1]);
            do j = i to cnt - 1; an[j] = an[j + 1]; al[j] = al[j + 1]; end;
          end;
          else do;
            al[i] = strip(al[i - 1]) || '; ' || strip(al[i]);
            do j = i - 1 to cnt - 1; an[j] = an[j + 1]; al[j] = al[j + 1]; end;
          end;
          cnt = cnt - 1; done = 0; leave;
        end;
      end;
    end;
    call symputx('LK_NSUP', nn - cnt);
    do i = 1 to cnt;
      step = i - 1; label = al[i]; n = an[i];
      if i > 1 then excluded = an[i - 1] - an[i]; else excluded = .;
      if 0 < n < &k then do; n = .; excluded = .; end;
      output;
    end;
    stop;
  run;
  data work._r_bal;
    set work._lk_bal end=eof;
    retain _ns 0;
    bin = (kind = 'binary');
    c1 = (bin and ((0 < n1 < &k) or (0 < arm_n1 - n1 < &k))) or (0 < arm_n1 < &k);
    c0 = (bin and ((0 < n0 < &k) or (0 < arm_n0 - n0 < &k))) or (0 < arm_n0 < &k);
    if c1 then do; _ns + (not missing(n1)) + (not missing(value1)) + (not missing(sd1)); call missing(n1, value1, sd1); end;
    if c0 then do; _ns + (not missing(n0)) + (not missing(value0)) + (not missing(sd0)); call missing(n0, value0, sd0); end;
    if c1 or c0 then do; _ns + (not missing(smd)); smd = .; end;
    if 0 < arm_n1 < &k then do; _ns + 1; arm_n1 = .; end;
    if 0 < arm_n0 < &k then do; _ns + 1; arm_n0 = .; end;
    if eof then call symputx('_lk_ns', _ns);
    drop _ns bin c1 c0;
  run;
  %let LK_NSUP = %eval(&LK_NSUP + &_lk_ns);
  data work._r_out;
    set work._lk_out end=eof;
    retain _ns 0;
    if 0 < n < &k then do;
      _ns + (not missing(n)) + (not missing(events)) + (not missing(person_years)) + (not missing(ir_per_1000py));
      call missing(n, events, person_years, ir_per_1000py);
    end;
    if 0 < events < &k then do; _ns + (not missing(events)) + (not missing(ir_per_1000py)); call missing(events, ir_per_1000py); end;
    if eof then call symputx('_lk_ns', _ns);
    drop _ns;
  run;
  %let LK_NSUP = %eval(&LK_NSUP + &_lk_ns);
  data work._r_est;
    set work._lk_est end=eof;
    retain _ns 0;
    if events1 < &k or events0 < &k then do;
      _ns + (not missing(hr)) + (not missing(lcl)) + (not missing(ucl)) + (not missing(log_hr)) + (not missing(se)) + (not missing(p));
      call missing(hr, lcl, ucl, log_hr, se, p);
    end;
    if 0 < events1 < &k then do; _ns + 1; events1 = .; end;
    if 0 < events0 < &k then do; _ns + 1; events0 = .; end;
    if eof then call symputx('_lk_ns', _ns);
    drop _ns;
  run;
  %let LK_NSUP = %eval(&LK_NSUP + &_lk_ns);
  data work._r_km;
    set work._lk_km end=eof;
    retain _ns 0;
    if (0 < n_risk < &k) or (0 < cum_events < &k) then do;
      _ns + (not missing(n_risk)) + (not missing(cum_events)) + (not missing(risk_km)) + (not missing(cif));
      call missing(n_risk, cum_events, risk_km, cif);
    end;
    if eof then call symputx('_lk_ns', _ns);
    drop _ns;
  run;
  %let LK_NSUP = %eval(&LK_NSUP + &_lk_ns);
  data work._r_hist;
    set work._lk_hist end=eof;
    retain _ns 0;
    if 0 < n1 < &k then do; _ns + 1; n1 = .; end;
    if 0 < n0 < &k then do; _ns + 1; n0 = .; end;
    if eof then call symputx('_lk_ns', _ns);
    drop _ns;
  run;
  %let LK_NSUP = %eval(&LK_NSUP + &_lk_ns);
  data work._r_summ;
    set work._lk_summ end=eof;
    retain _ns 0;
    if name in ('match_n1', 'match_n0', 'match_unmatched1') and 0 < value < &k then do; _ns + 1; value = .; end;
    if eof then call symputx('_lk_ns', _ns);
    drop _ns;
  run;
  %let LK_NSUP = %eval(&LK_NSUP + &_lk_ns);
  data work._r_counts;
    set work._lk_counts end=eof;
    retain _ns 0;
    if 0 < value < &k then do; _ns + 1; value = .; end;
    if eof then call symputx('_lk_ns', _ns);
    drop _ns;
  run;
  %let LK_NSUP = %eval(&LK_NSUP + &_lk_ns);

  %_lk_linked_guard(k=&k);
  %if &LK_FAIL %then %return;

  /* defence in depth: no count field may still hold 1..k-1 */
  %let _lk_bad = ;
  %_lk_assert(work._r_att, n excluded);
  %_lk_assert(work._r_bal, n1 n0 arm_n1 arm_n0);
  %_lk_assert(work._r_out, n events);
  %_lk_assert(work._r_est, events1 events0);
  %_lk_assert(work._r_km, n_risk cum_events);
  %_lk_assert(work._r_hist, n1 n0);
  %if %length(&_lk_bad) %then %do;
    %let _lk_rmsg = Aggregate result withheld pending local disclosure review;
    %lk_refuse(release, _lk_rmsg);
  %end;
  %lk_check(release);
%mend lk_release;

%macro lk_release_dq(k=,linked=0);
  %global LK_DQ_HOLD LK_DQ_NSUP _lk_priv_bad;
  %local _lk_dqbad _lk_dqdups _lk_rmsg;
  %let LK_DQ_HOLD=0;
  %let LK_DQ_NSUP=.;
  %let _lk_priv_bad=0;
  %_lk_guard_schema(_LK_DQ,%str('RULE_ID','TABLE','FIELD','CHECK','SEVERITY','N_CHECKED','N_FAIL','PCT_FAIL','STATUS'),9);
  %lk_check(dq);
  %if &LK_FAIL %then %return;
  %if &_lk_priv_bad %then %do;
    %let _lk_rmsg=Aggregate result withheld pending local disclosure review;
    %lk_refuse(dq,_lk_rmsg); %return;
  %end;
  /* Row-level counts, not patient counts. Table/exists flags may be
     structural, and must not be treated as a subgroup count. */
  proc sql;
    create table work._lk_dq_bad as select 1 as bad from work._lk_dq
      where missing(n_checked) or missing(n_fail) or n_checked<0 or n_fail<0
         or (check not in ('table','exists') and n_fail>n_checked);
    create table work._lk_dq_dups as select rule_id from work._lk_dq group by rule_id having count(*) ne 1;
    create table work._lk_dq_mask as
      select distinct table from work._lk_dq where
         (n_checked>0 and n_checked<&k)
         or (check not in ('table','exists') and ((n_fail>0 and n_fail<&k) or
             (n_checked-n_fail>0 and n_checked-n_fail<&k)))
      union select distinct a.table from work._lk_dq a,work._lk_dq b
         where a.table=b.table and abs(a.n_checked-b.n_checked)>0 and abs(a.n_checked-b.n_checked)<&k
      union select distinct a.table from work._lk_dq a,work._lk_dq b
         where a.table=b.table and a.check not in ('table','exists') and b.check not in ('table','exists')
         and ((abs(a.n_fail-b.n_fail)>0 and abs(a.n_fail-b.n_fail)<&k)
              or (abs((a.n_checked-a.n_fail)-(b.n_checked-b.n_fail))>0
                  and abs((a.n_checked-a.n_fail)-(b.n_checked-b.n_fail))<&k));
    %if &linked %then %do;
      create table work._lk_dq_person as
        select distinct d.table from work._lk_dq d,
         (select n as n from work._lk_att union all select value as n from work._lk_counts) as c
        where d.table='person' and abs(d.n_checked-c.n)>0 and abs(d.n_checked-c.n)<&k;
      create table work._lk_dq_mask2 as select table from work._lk_dq_mask
        union select table from work._lk_dq_person;
    %end;
    %else %do;
      create table work._lk_dq_mask2 as select table from work._lk_dq_mask;
    %end;
    create table work._lk_dq_out as select d.*,case when missing(m.table) then 0 else 1 end as _hold
      from work._lk_dq d left join work._lk_dq_mask2 m on d.table=m.table order by d.rule_id;
  quit;
  %lk_check(dq); %if &LK_FAIL %then %return;
  proc sql noprint;
    select count(*) into :_lk_dqbad trimmed from work._lk_dq_bad;
    select count(*) into :_lk_dqdups trimmed from work._lk_dq_dups;
  quit;
  %if &_lk_dqbad>0 or &_lk_dqdups>0 %then %do;
    %let _lk_rmsg=Aggregate result withheld pending local disclosure review;
    %lk_refuse(dq,_lk_rmsg); %return;
  %end;
  data work._r_dq;
    set work._lk_dq_out;
    if _hold then do;
      call missing(n_checked,n_fail,pct_fail,status);
      call symputx('LK_DQ_HOLD',1,'G');
    end;
    else do;
      if n_fail>0 and n_fail<&k then call missing(n_fail,pct_fail);
      if n_checked>0 and n_checked<&k then call missing(n_checked);
    end;
    drop _hold;
  run;
  %lk_check(dq);
%mend lk_release_dq;


/* Known exact ACNU relationships only; disclosure review at the data site
   remains mandatory. This source port is not an executed SAS validation. */
%macro _lk_guard_schema(ds, cols, n);
  %local _cnt _n;
  proc sql noprint;
    select count(*), sum(case when upcase(name) in (&cols) then 1 else 0 end)
      into :_n trimmed, :_cnt trimmed
      from dictionary.columns where libname='WORK' and memname=upcase("&ds");
  quit;
  %if %length(&_n)=0 or %length(&_cnt)=0 %then %let _lk_priv_bad=1;
  %else %if &_n ne &n or &_cnt ne &n %then %let _lk_priv_bad=1;
%mend;

%macro _lk_linked_guard(k=);
  %global _lk_priv_bad;
  %local _i _p _m _w _need _arm _hit _lk_qn _lk_en _lk_kn _lk_qbad _lk_qdup _lk_edup _lk_ediff
    _lk_kbad _lk_kdup _lk_bbad _lk_bdup _lk_bip _lk_bnest _lk_sdup _lk_cdup _lk_cnum _lk_cunk _lk_sunk
    _lk_covrisk _lk_matchrisk _lk_hist1 _lk_hist0 _lk_ev1 _lk_km1 _lk_ev0 _lk_km0 _lk_rmsg;
  %let _lk_priv_bad=0;
  %let _i=%sysfunc(min(1,%index(&C_estimands,ITT)));
  %let _p=%sysfunc(min(1,%index(&C_estimands,PP)));
  %let _m=%sysfunc(min(1,%index(&C_ps_methods,match)));
  %let _w=%sysfunc(min(1,%index(&C_ps_methods,iptw)));
  %let _need=%eval((&_i+&_p)*(1+&_m+&_w));
  %_lk_guard_schema(_LK_OUT,%str('ANALYSIS','METHOD','ARM','N','EVENTS','PERSON_YEARS','IR_PER_1000PY'),7);
  %_lk_guard_schema(_LK_EST,%str('ANALYSIS','METHOD','HR','LCL','UCL','LOG_HR','SE','P','EVENTS1','EVENTS0'),10);
  %_lk_guard_schema(_LK_KM,%str('ANALYSIS','METHOD','ARM','DAY','N_RISK','CUM_EVENTS','RISK_KM','CIF'),8);
  %_lk_guard_schema(_LK_BAL,%str('METHOD','COVARIATE','LEVEL','KIND','N1','N0','ARM_N1','ARM_N0','VALUE1','VALUE0','SD1','SD0','SMD'),13);
  %_lk_guard_schema(_LK_HIST,%str('BIN_LO','BIN_HI','N1','N0'),4);
  %_lk_guard_schema(_LK_ATT,%str('STEP','LABEL','N'),3);
  %_lk_guard_schema(_LK_COUNTS,%str('NAME','VALUE'),2);
  %_lk_guard_schema(_LK_SUMM,%str('NAME','VALUE'),2);
  %lk_check(release);
  %if &LK_FAIL %then %return;
  %if &_lk_priv_bad or &_need=0 %then %goto priv_refuse;

  /* SQL_BEGIN: aggregate-only exact source contract. */
  proc sql;
    create table work._lk_priv_sizes as
    select
      max(case when name='n' then value else . end) as n,
      max(case when name='n1' then value else . end) as n1,
      max(case when name='n0' then value else . end) as n0,
      max(case when name='match_n1' then value else . end) as m1,
      max(case when name='match_n0' then value else . end) as m0,
      max(case when name='match_unmatched1' then value else . end) as u1
    from (select name,value from work._lk_counts
          union all select name,value from work._lk_summ) as v;
    create table work._lk_priv_qbad as
      select 1 as bad from work._lk_out q,work._lk_priv_sizes s
      where q.arm not in (0,1) or q.analysis not in ('ITT','PP') or q.method not in ('crude','match','iptw')
        or missing(q.n) or missing(q.events) or q.events<0 or q.events>q.n or q.events ne floor(q.events)
        or q.n ne (case when q.method='match' and q.arm=1 then s.m1 when q.method='match' then s.m0
                       when q.arm=1 then s.n1 else s.n0 end);
    create table work._lk_priv_qdup as select arm,analysis,method from work._lk_out group by arm,analysis,method having count(*) ne 1;
    create table work._lk_priv_edup as select analysis,method from work._lk_est group by analysis,method having count(*) ne 1;
    create table work._lk_priv_ediff as select 1 as bad from work._lk_out q
      left join work._lk_est e on q.analysis=e.analysis and q.method=e.method
      where missing(e.method) or q.events ne (case when q.arm=1 then e.events1 else e.events0 end);
    create table work._lk_priv_kbad as select 1 as bad from work._lk_km m
      left join work._lk_out q on m.analysis=q.analysis and m.method=q.method and m.arm=q.arm
      where missing(q.n) or missing(m.day) or m.day ne floor(m.day) or m.day<1
       or missing(m.n_risk) or missing(m.cum_events) or m.n_risk<0 or m.n_risk>q.n or m.cum_events<0 or m.cum_events>q.events
       or m.n_risk ne floor(m.n_risk) or m.cum_events ne floor(m.cum_events);
    create table work._lk_priv_kdup as select arm,analysis,method,day from work._lk_km group by arm,analysis,method,day having count(*) ne 1;
    create table work._lk_priv_bbad as select 1 as bad from work._lk_bal b,work._lk_priv_sizes s
      where b.kind not in ('binary','continuous') or b.method not in ('crude','match','iptw')
        or b.arm_n1 ne (case when b.method='match' then s.m1 else s.n1 end)
        or b.arm_n0 ne (case when b.method='match' then s.m0 else s.n0 end)
        or (b.kind='binary' and (missing(b.n1) or missing(b.n0) or b.n1<0 or b.n0<0 or b.n1>b.arm_n1 or b.n0>b.arm_n0 or b.n1 ne floor(b.n1) or b.n0 ne floor(b.n0)));
    create table work._lk_priv_bdup as select method,covariate,level from work._lk_bal group by method,covariate,level having count(*) ne 1;
    create table work._lk_priv_bip as select 1 as bad from work._lk_bal i left join work._lk_bal c
      on i.covariate=c.covariate and i.level=c.level and c.method='crude'
      where i.method='iptw' and (missing(c.method) or i.kind ne c.kind or i.n1 ne c.n1 or i.n0 ne c.n0);
    create table work._lk_priv_cov as select distinct covariate from work._lk_bal
      where kind='binary' and ((n1>0 and n1<&k) or (n0>0 and n0<&k)
       or (arm_n1-n1>0 and arm_n1-n1<&k) or (arm_n0-n0>0 and arm_n0-n0<&k))
      union select distinct a.covariate from work._lk_bal a,work._lk_bal b
      where a.covariate=b.covariate and a.level=b.level and a.kind='binary' and a.method='crude' and b.method='match'
       and ((a.n1-b.n1>0 and a.n1-b.n1<&k) or (a.n0-b.n0>0 and a.n0-b.n0<&k)
        or ((a.arm_n1-a.n1)-(b.arm_n1-b.n1)>0 and (a.arm_n1-a.n1)-(b.arm_n1-b.n1)<&k)
        or ((a.arm_n0-a.n0)-(b.arm_n0-b.n0)>0 and (a.arm_n0-a.n0)-(b.arm_n0-b.n0)<&k));
    create table work._lk_priv_bnest as select 1 as bad from work._lk_bal b
      left join work._lk_bal a on a.covariate=b.covariate and a.level=b.level and a.method='crude'
      where b.method='match' and b.kind='binary' and (missing(a.method) or b.n1>a.n1 or b.n0>a.n0
         or b.arm_n1-b.n1>a.arm_n1-a.n1 or b.arm_n0-b.n0>a.arm_n0-a.n0);
    create table work._lk_priv_points as
      select q.arm,'E' as kind length=1,1 as terminal,0 as day,q.analysis,q.method,q.n,q.events as x from work._lk_out q
      union all select m.arm,'E',0,m.day,m.analysis,m.method,q.n,m.cum_events
        from work._lk_km m,work._lk_out q where m.arm=q.arm and m.method=q.method and m.analysis=q.analysis
      union all select m.arm,'R',0,m.day,m.analysis,m.method,q.n,m.n_risk
        from work._lk_km m,work._lk_out q where m.arm=q.arm and m.method=q.method and m.analysis=q.analysis;
    create table work._lk_priv_wide as select arm,kind,terminal,day,count(*) as nr,
      max(case when method='crude' then n else . end) as nc,
      max(case when method='match' then n else . end) as nm,
      max(case when method='crude' and analysis='ITT' then x else . end) as ci,
      max(case when method='crude' and analysis='PP' then x else . end) as cp,
      max(case when method='match' and analysis='ITT' then x else . end) as mi,
      max(case when method='match' and analysis='PP' then x else . end) as mp,
      max(case when method='iptw' and analysis='ITT' then x else . end) as wi,
      max(case when method='iptw' and analysis='PP' then x else . end) as wp
      from work._lk_priv_points group by arm,kind,terminal,day
      order by arm,kind,terminal,day;
  quit;
  /* SQL_END */
  %lk_check(release); %if &LK_FAIL %then %return;
  proc sql noprint;
    select count(*) into :_lk_qn trimmed from work._lk_out;
    select count(*) into :_lk_en trimmed from work._lk_est;
    select count(*) into :_lk_kn trimmed from work._lk_km;
    select count(*) into :_lk_qbad trimmed from work._lk_priv_qbad;
    select count(*) into :_lk_qdup trimmed from work._lk_priv_qdup;
    select count(*) into :_lk_edup trimmed from work._lk_priv_edup;
    select count(*) into :_lk_ediff trimmed from work._lk_priv_ediff;
    select count(*) into :_lk_kbad trimmed from work._lk_priv_kbad;
    select count(*) into :_lk_kdup trimmed from work._lk_priv_kdup;
    select count(*) into :_lk_bbad trimmed from work._lk_priv_bbad;
    select count(*) into :_lk_bdup trimmed from work._lk_priv_bdup;
    select count(*) into :_lk_bip trimmed from work._lk_priv_bip;
    select count(*) into :_lk_bnest trimmed from work._lk_priv_bnest;
    select count(*) into :_lk_sdup trimmed from
      (select name from work._lk_summ group by name having count(*) ne 1) as d;
    select count(*) into :_lk_cdup trimmed from
      (select name from work._lk_counts group by name having count(*) ne 1) as d;
    select count(*) into :_lk_cnum trimmed from work._lk_counts;
    select count(*) into :_lk_cunk trimmed from work._lk_counts where name not in ('n','n1','n0');
    select count(*) into :_lk_sunk trimmed from work._lk_summ where name not in
      ('ps_converged','c_statistic','ps_mean1','ps_mean0','match_caliper_logit','match_n1','match_n0','match_unmatched1','iptw_ess1','iptw_ess0','iptw_mean_w1','iptw_mean_w0');
    select count(*) into :_lk_covrisk trimmed from work._lk_priv_cov;
  quit;
  %lk_check(release); %if &LK_FAIL %then %return;
  %if &_lk_qn ne %eval(2*&_need) or &_lk_en ne &_need or &_lk_kn ne %eval(2*&_need*%lk_nwords(&C_km_days)) or
      %eval(&_lk_qbad+&_lk_qdup+&_lk_edup+&_lk_ediff+&_lk_kbad+&_lk_kdup+&_lk_bbad+&_lk_bdup+&_lk_bip+&_lk_bnest+&_lk_sdup+&_lk_cdup+&_lk_cunk+&_lk_sunk)>0 or &_lk_cnum ne 3
      %then %goto priv_refuse;
  data _null_;
    set work._lk_priv_sizes;
    if nmiss(n,n1,n0)>0 or n ne n1+n0 or min(n1,n0)<0 or n ne floor(n) or n1 ne floor(n1) or n0 ne floor(n0) then call symputx('_lk_priv_bad',1,'G');
    if (n1>0 and n1<&k) or (n0>0 and n0<&k) then call symputx('_lk_priv_bad',1,'G');
    matchrisk=0;
    if &_m then do;
      if nmiss(m1,m0,u1)>0 or m1<0 or m0<0 or m1>n1 or m0>n0 or u1 ne n1-m1
        or m1 ne floor(m1) or m0 ne floor(m0) then call symputx('_lk_priv_bad',1,'G');
      matchrisk=(m1>0 and m1<&k) or (m0>0 and m0<&k) or (n1-m1>0 and n1-m1<&k) or (n0-m0>0 and n0-m0<&k);
    end;
    call symputx('_lk_matchrisk',matchrisk,'L');
  run;
  data _null_;
    set work._lk_hist end=eof; retain s1 s0 rows 0 hist1 hist0 0;
    rows+1; s1+n1; s0+n0;
    if nmiss(n1,n0)>0 or n1<0 or n0<0 or n1 ne floor(n1) or n0 ne floor(n0)
      or bin_lo ne (rows-1)/20 or bin_hi ne rows/20 then call symputx('_lk_priv_bad',1,'G');
    if n1>0 and n1<&k then hist1=1;
    if n0>0 and n0<&k then hist0=1;
    if eof then do;
      set work._lk_priv_sizes(rename=(n1=total1 n0=total0));
      if rows ne 20 or s1 ne total1 or s0 ne total0 then call symputx('_lk_priv_bad',1,'G');
      call symputx('_lk_hist1',hist1,'L'); call symputx('_lk_hist0',hist0,'L');
    end;
  run;
  data _null_; set work._lk_att end=eof; retain prev .;
    if missing(n) or n<0 or n ne floor(n) or (not missing(prev) and n>prev) then call symputx('_lk_priv_bad',1,'G');
    prev=n;
    if eof then do; set work._lk_priv_sizes(rename=(n=total)); if prev ne total then call symputx('_lk_priv_bad',1,'G'); end;
  run;
  %lk_check(release); %if &LK_FAIL %then %return;
  %if &_lk_priv_bad %then %goto priv_refuse;

  /* Event and same-day risk atoms. Temporal event atom differences are
     monotone, but ITT-only versus PP risk differences need not be. */
  data work._lk_priv_flags(keep=arm eventrisk curverisk);
    set work._lk_priv_wide; by arm kind terminal day;
    array a[6] _temporary_; array prev[6] _temporary_;
    array rg[4] _temporary_; array pg[4] _temporary_;
    array _days[%lk_nwords(&C_km_days)] _temporary_ (&C_km_days);
    eventrisk=0;curverisk=0; bad=0;
    if nr ne &_need or missing(nc) then bad=1;
    if terminal=0 then do;
      known_day=0;
      do j=1 to dim(_days); if day=_days[j] then known_day=1;end;
      if known_day=0 then bad=1;
    end;
    if &_i and (missing(ci) or (&_m and missing(mi)) or (&_w and wi ne ci)) then bad=1;
    if &_p and (missing(cp) or (&_m and missing(mp)) or (&_w and wp ne cp)) then bad=1;
    if &_m and missing(nm) then bad=1;
    do j=1 to 6; a[j]=0; end;
    if &_i and &_p then do; a[1]=cp;a[2]=ci-cp;a[3]=nc-ci; end;
    else do; a[1]=ifn(&_i,ci,cp);a[3]=nc-a[1]; end;
    if &_m then do;
      if &_i and &_p then do; a[4]=mp;a[5]=mi-mp;a[6]=nm-mi; end;
      else do; a[4]=ifn(&_i,mi,mp);a[6]=nm-a[4]; end;
      do j=1 to 3; a[j]=a[j]-a[j+3]; end;
    end;
    if first.kind then do;
      do j=1 to 6;prev[j]=0;end;
      pg[1]=nc;pg[2]=nc;pg[3]=0;pg[4]=0;
      if &_m then do;pg[1]=nc-nm;pg[2]=nc-nm;pg[3]=nm;pg[4]=nm;end;
    end;
    do j=1 to 6;
      if missing(a[j]) or a[j]<0 or a[j] ne floor(a[j]) then bad=1;
      if a[j]>0 and a[j]<&k then do;
        if kind='E' and terminal=1 then eventrisk=1; else curverisk=1;
      end;
      if kind='E' and j not in (3,6) then do;
        delta=a[j]-prev[j];
        if delta<0 then bad=1;
        if delta>0 and delta<&k then curverisk=1;
      end;
      prev[j]=a[j];
    end;
    if kind='R' then do;
      rg[1]=ci;rg[2]=cp;rg[3]=0;rg[4]=0;
      if &_m then do;rg[1]=ci-mi;rg[2]=cp-mp;rg[3]=mi;rg[4]=mp;end;
      do j=1 to 4;
        if ((j in (1,3) and &_i) or (j in (2,4) and &_p)) then do;
          delta=pg[j]-rg[j]; if missing(delta) or delta<0 then bad=1;
          if delta>0 and delta<&k then curverisk=1;
          pg[j]=rg[j];
        end;
      end;
    end;
    if bad then call symputx('_lk_priv_bad',1,'G');
    output;
  run;

  /* Non-outcome exits strictly before t can be reconstructed when the
     previous cumulative event count is known: adjacent integer day or
     unchanged cumulative count. Do not subtract the same-day count. */
  proc sql;
    create table work._lk_priv_xt as select m.*,q.n from work._lk_km m,work._lk_out q
      where m.arm=q.arm and m.method=q.method and m.analysis=q.analysis
      order by m.arm,m.analysis,m.method,m.day;
  quit;
  data work._lk_priv_exits(keep=arm analysis method day exits exitrisk);
    set work._lk_priv_xt; by arm analysis method day;
    retain pd pc lastx;
    if first.method then do; pd=.;pc=.;lastx=0;end;
    exits=.; prior=.; exitrisk=0;
    if day<=1 then prior=0;
    else if not missing(pd) and (day-pd=1 or cum_events=pc) then prior=pc;
    if not missing(prior) then do;
      exits=n-n_risk-prior;
      if exits<0 or exits<lastx then call symputx('_lk_priv_bad',1,'G');
      if (exits>0 and exits<&k) or (exits-lastx>0 and exits-lastx<&k) then exitrisk=1;
      lastx=exits;
    end;
    pd=day;pc=cum_events;
  run;
  proc sql;
    create table work._lk_priv_xwide as select arm,day,max(exitrisk) as exitrisk,
      max(case when method='crude' and analysis='ITT' then exits else . end) as ci,
      max(case when method='crude' and analysis='PP' then exits else . end) as cp,
      max(case when method='match' and analysis='ITT' then exits else . end) as mi,
      max(case when method='match' and analysis='PP' then exits else . end) as mp,
      max(case when method='iptw' and analysis='ITT' then exits else . end) as wi,
      max(case when method='iptw' and analysis='PP' then exits else . end) as wp
      from work._lk_priv_exits group by arm,day order by arm,day;
  quit;
  data work._lk_priv_xflags(keep=arm eventrisk curverisk);
    set work._lk_priv_xwide; by arm day;
    array v[6] ci cp mi mp wi wp;
    array g[6] _temporary_; array lg[6] _temporary_;
    eventrisk=0; curverisk=exitrisk;
    if first.arm then do j=1 to 6;lg[j]=0;end;
    if &_w and ((not missing(ci) and not missing(wi) and ci ne wi) or (not missing(cp) and not missing(wp) and cp ne wp)) then call symputx('_lk_priv_bad',1,'G');
    g[1]=ci;g[2]=cp;g[3]=mi;g[4]=mp;g[5]=.;g[6]=.;
    if &_m then do;
      if not missing(ci) and not missing(mi) then g[5]=ci-mi;
      if not missing(cp) and not missing(mp) then g[6]=cp-mp;
    end;
    do j=1 to 6;
      if not missing(g[j]) then do;
        if g[j]<0 or g[j]<lg[j] then call symputx('_lk_priv_bad',1,'G');
        if (g[j]>0 and g[j]<&k) or (g[j]-lg[j]>0 and g[j]-lg[j]<&k) then curverisk=1;
        lg[j]=g[j];
      end;
    end;
    do j=1 to 5 by 2;
      if not missing(g[j]) and not missing(g[j+1]) then do;
        delta=g[j+1]-g[j];
        if delta<0 then call symputx('_lk_priv_bad',1,'G');
        if delta>0 and delta<&k then curverisk=1;
      end;
    end;
  run;
  data work._lk_priv_allflags; set work._lk_priv_flags work._lk_priv_xflags; run;
  proc sql noprint;
    select coalesce(max(eventrisk),0),coalesce(max(curverisk),0) into :_lk_ev1 trimmed,:_lk_km1 trimmed from work._lk_priv_allflags where arm=1;
    select coalesce(max(eventrisk),0),coalesce(max(curverisk),0) into :_lk_ev0 trimmed,:_lk_km0 trimmed from work._lk_priv_allflags where arm=0;
  quit;
  %lk_check(release); %if &LK_FAIL %then %return;
  %if &_lk_priv_bad %then %goto priv_refuse;

  /* Mask linked quantitative families. Nulls do not mean each value was <k. */
  proc sql;
    create table work._lk_priv_bmask as select b.*,case when missing(c.covariate) then 0 else 1 end as _unsafe
       from work._r_bal b left join work._lk_priv_cov c on b.covariate=c.covariate
       order by b.covariate,b.method,b.level;
  quit;
  data work._r_bal;
    set work._lk_priv_bmask; by covariate method level;
    /* Index-year level labels are data-derived. Collapse the whole unsafe
       family without changing the model, one placeholder per method. */
    if _unsafe then do;
      call missing(n1,n0,value1,value0,sd1,sd0,smd);
      if not missing(level) then do;
        if not first.method then delete;
        call missing(level,arm_n1,arm_n0);
      end;
    end;
    if &_lk_matchrisk and method='match' then call missing(n1,n0,arm_n1,arm_n0,value1,value0,sd1,sd0,smd);
    drop _unsafe;
  run;
  data work._r_hist; set work._r_hist;
    if &_lk_covrisk>0 or &_lk_hist1 then n1=.;
    if &_lk_covrisk>0 or &_lk_hist0 then n0=.;
  run;
  data work._r_summ; set work._r_summ;
    if &_lk_matchrisk and substr(name,1,6)='match_' then value=.;
    if (&_lk_hist1 or &_lk_hist0 or &_lk_covrisk>0) and name in
      ('c_statistic','ps_mean1','ps_mean0','match_caliper_logit','iptw_ess1','iptw_ess0','iptw_mean_w1','iptw_mean_w0') then value=.;
    if &_lk_covrisk>0 and name='ps_converged' then value=.;
  run;
  %global LK_MASK_TERMS;
  %let LK_MASK_TERMS=%sysfunc(min(1,&_lk_covrisk));
  data work._r_out; set work._r_out;
    if &_lk_matchrisk and method='match' then call missing(n,events,person_years,ir_per_1000py);
    else if (arm=1 and &_lk_ev1) or (arm=0 and &_lk_ev0) then call missing(events,person_years,ir_per_1000py);
  run;
  data work._r_est; set work._r_est;
    if &_lk_matchrisk and method='match' then call missing(events1,events0,hr,lcl,ucl,log_hr,se,p);
    if &_lk_ev1 then events1=.;
    if &_lk_ev0 then events0=.;
    if &_lk_ev1 or &_lk_ev0 then call missing(hr,lcl,ucl,log_hr,se,p);
  run;
  data work._r_km; set work._r_km;
    if (&_lk_matchrisk and method='match') or (arm=1 and (&_lk_ev1 or &_lk_km1)) or (arm=0 and (&_lk_ev0 or &_lk_km0)) then
      call missing(n_risk,cum_events,risk_km,cif);
  run;
  %let LK_NSUP=.;
  %lk_check(release); %return;

%priv_refuse:
  %let _lk_rmsg=Aggregate result withheld pending local disclosure review;
  %lk_refuse(release,_lk_rmsg);
%mend _lk_linked_guard;
