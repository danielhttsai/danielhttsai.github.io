/*===========================================================================
  Study Lock-in - SAS library: release filter
  Nothing leaves the site except what passes through %lk_release: aggregate
  tables only, every count between 1 and min_cell - 1 suppressed, together
  with every figure that would let it be recomputed. Mirrors r/lk_release.R.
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
    proc sql noprint; select count(*) into :_lk_c trimmed from &ds where 0 < &f < &_lk_k; quit;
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

  /* defence in depth: no count field may still hold 1..k-1 */
  %let _lk_bad = ;
  %_lk_assert(work._r_att, n excluded);
  %_lk_assert(work._r_bal, n1 n0 arm_n1 arm_n0);
  %_lk_assert(work._r_out, n events);
  %_lk_assert(work._r_est, events1 events0);
  %_lk_assert(work._r_km, n_risk cum_events);
  %_lk_assert(work._r_hist, n1 n0);
  %if %length(&_lk_bad) %then %do;
    %let _lk_rmsg = small cell left in &_lk_bad;
    %lk_refuse(release, _lk_rmsg);
  %end;
  %lk_check(release);
%mend lk_release;

%macro lk_release_dq(k=);
  data work._r_dq;
    set work._lk_dq end=eof;
    retain _ns 0;
    if 0 < n_fail < &k then do; _ns + 1; n_fail = .; pct_fail = .; end;
    if 0 < n_checked < &k then n_checked = .;
    if eof then call symputx('LK_DQ_NSUP', _ns);
    drop _ns;
  run;
%mend lk_release_dq;
