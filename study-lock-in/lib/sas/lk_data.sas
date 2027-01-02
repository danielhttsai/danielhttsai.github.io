/*===========================================================================
  Study Lock-in - SAS library: inputs, data quality checks, adapters
  Every design reads one analytic layer, whatever the source data model:
    work._lk_person(pid, birth_year, sex, obs_start, obs_end, death_date, death_cause)
    work._lk_dx(pid, date, code, vocab, setting, primary)   setting I/O, vocab 10/9
    work._lk_rx(pid, date, code, days)
    work._lk_visit(pid, date, setting)
  Inputs are read through views, so nothing is copied before it is filtered.
  Mirrors r/lk_data.R.
 ===========================================================================*/

%global LK_ALIASED _lk_dmsg LK_DQ_OVERALL;

/* rules csv -> work._lk_rules */
%macro lk_read_rules(path);
  data work._lk_rules(keep=rule_id role table field alias check param severity seq);
    length ln $2048 rule_id role table field alias check $64 param $1024 severity $8;
    infile "%superq(path)" lrecl=2048 truncover termstr=lf;
    input ln $char2048.;
    ln = compress(ln, '0D'x);
    if ln = '' or substr(ln, 1, 1) = '#' or ln =: 'rule_id,' then delete;
    rule_id = scan(ln, 1, ',', 'm'); role = scan(ln, 2, ',', 'm'); table = scan(ln, 3, ',', 'm');
    field = scan(ln, 4, ',', 'm'); alias = scan(ln, 5, ',', 'm'); check = scan(ln, 6, ',', 'm');
    param = scan(ln, 7, ',', 'm'); severity = scan(ln, 8, ',', 'm');
    seq + 1;
  run;
%mend lk_read_rules;

/* libnames from site.cfg sas.lib.<name> = path; tables from sas.<role> */
%macro lk_load_inputs;
  %local i n role ref lib mem colon;
  %if &LK_FAIL %then %return;
  data _null_;
    set work._lk_site(where=(key =: 'sas.lib.')) end=e;
    i + 1;
    call symputx(cats('_lkl', i), substr(key, 9));
    call symputx(cats('_lkp', i), value);
    if e then call symputx('_lkln', i);
  run;
  %let n = 0;
  %if %symexist(_lkln) %then %let n = &_lkln;
  %do i = 1 %to &n;
    libname &&_lkl&i "%superq(_lkp&i)" access=readonly;
  %end;
  %lk_check(inputs);
  proc sql noprint;
    select distinct role into :_lkr1-:_lkr99 from work._lk_rules;
    %let _lkrn = &sqlobs;
  quit;
  data work._lk_cols; length role $64 name $64 type 8; stop; run;
  %let LK_ALIASED = ;
  %do i = 1 %to &_lkrn;
    %let role = &&_lkr&i;
    %lk_kv(work._lk_site, sas.&role, _lk_ref);
    %let ref = %sysfunc(strip(%superq(_lk_ref)));
    %global _lkhas_&role _lkcfg_&role;
    %let _lkhas_&role = 0;
    %let _lkcfg_&role = %eval(%length(&ref) > 0);
    %if %length(&ref) = 0 %then %goto next;
    %let colon = %eval(%index(&ref, :) > 0);
    %let lib = %upcase(%scan(&ref, 1, .));
    %let mem = %upcase(%scan(%sysfunc(compress(&ref, :)), 2, .));
    /* every member dataset: HWDC splits a file by year or month */
    proc sql noprint;
      create table work._lk_mem as select memname from dictionary.tables
        where libname = "&lib" and memtype in ('DATA', 'VIEW') and
        %if &colon %then substr(memname, 1, %length(&mem)) = "&mem"; %else memname = "&mem"; order by memname;
    quit;
    %if &sqlobs = 0 %then %goto next;
    %let _lkhas_&role = 1;
    /* The fields the rules name, found in each member under the current or the
       legacy name. A field held as text in some members and as a number in
       others (FEE_YM and SEQ_NO from 2018) becomes text everywhere. */
    proc sql noprint;
      create table work._lk_mc as select memname, upcase(name) as name length=32,
        case when type = 'num' then 1 else 2 end as type, length from dictionary.columns
        where libname = "&lib" and memname in (select memname from work._lk_mem);
      create table work._lk_need0 as select distinct upcase(field) as field length=32, upcase(alias) as alias length=32
        from work._lk_rules where role = "&role" and field ne ''
        union select distinct upcase(param) as field length=32, '' as alias length=32
        from work._lk_rules where role = "&role" and check = 'order';
      create table work._lk_need as select field, max(alias) as alias length=32 from work._lk_need0 group by field;
      create table work._lk_mn as select m.memname, n.field, n.alias from work._lk_mem m, work._lk_need n;
      create table work._lk_src as
        select mn.memname, mn.field,
               case when f.name is not null then f.name when a.name is not null then a.name else '' end as src length=32,
               coalesce(f.type, a.type) as type, coalesce(f.length, a.length) as length
        from work._lk_mn mn
             left join work._lk_mc f on f.memname = mn.memname and f.name = mn.field
             left join work._lk_mc a on a.memname = mn.memname and a.name = mn.alias and mn.alias ne ''
        order by mn.memname, mn.field;
      create table work._lk_ft as select field, max(type) as type,
        max(case when type = 2 then length else 16 end) as length
        from work._lk_src where src ne '' group by field;
      select cats(field, ' $', length) into :_lk_len separated by ' ' from work._lk_ft where type = 2;
    quit;
    %if &sqlobs = 0 %then %let _lk_len = ;
    proc sql;
      create table work._lk_src2 as select s.*, t.type as ftype from work._lk_src s, work._lk_ft t
        where s.field = t.field and s.src ne '' order by s.memname, s.field;
    quit;
    filename _lkgen temp;
    data _null_;
      file _lkgen lrecl=32767;
      set work._lk_src2 end=eof;
      by memname;
      length keep ren conv ln $32767 vn $64;
      retain keep ren conv '' k 0 nm 0;
      if first.memname then do; keep = ''; ren = ''; conv = ''; nm + 1; end;
      vn = cats("work._rm_&role._", nm);
      keep = catx(' ', keep, src);
      if type = 1 and ftype = 2 then do;
        k + 1;
        ren = catx(' ', ren, cats(src, '=__n', k));
        conv = catx(' ', conv, cats(field, '=strip(put(__n', k, ',best16.)); drop __n', k, ';'));
      end;
      else if src ne field then ren = catx(' ', ren, cats(src, '=', field));
      if last.memname then do;
        ln = 'data ' || strip(vn) || ' / view=' || strip(vn) || ';'; put ln;
        %if %length(&_lk_len) %then %do; put "  length &_lk_len;"; %end;
        ln = "  set &lib.." || strip(memname) || '(keep=' || strip(keep);
        if ren ne '' then ln = strip(ln) || ' rename=(' || strip(ren) || ')';
        ln = '  ' || strip(ln) || ');'; put ln;
        if conv ne '' then do; ln = '  ' || strip(conv); put ln; end;
        put 'run;';
      end;
      if eof then do;
        put "data work._raw_&role / view=work._raw_&role;";
        %if %length(&_lk_len) %then %do; put "  length &_lk_len;"; %end;
        put "  set";
        do j = 1 to nm; ln = cats("    work._rm_&role._", j); put ln; end;
        put "  ;";
        put "run;";
      end;
    run;
    %include _lkgen;
    filename _lkgen clear;
    data work._lk_c1(keep=role name type);
      length role $64 name $64;
      set work._lk_ft;
      role = "&role"; name = field;
    run;
    proc append base=work._lk_cols data=work._lk_c1 force; run;
    %next:
  %end;
  /* variable types, one macro variable per role: _lkt_<role> = " FIELD=1 FIELD=2 "
     (1 num, 2 char); OMOP column names are too long for one variable per field */
  proc sort data=work._lk_cols; by role name; run;
  data _null_;
    set work._lk_cols;
    by role;
    length s $32767;
    retain s;
    if first.role then s = '';
    s = catx(' ', s, cats(upcase(name), '=', type));
    if last.role then call symputx(cats('_lkt_', role), s, 'G');
  run;
  %lk_check(inputs);
%mend lk_load_inputs;

%macro _lk_t(role, field);
  %local nm s p f;
  %let nm = _lkt_&role;
  %let f = %upcase(&field);
  %if %symexist(&nm) %then %do;
    %let s = %str( )&&&nm%str( );
    %let p = %index(&s, %str( )&f=);
    %if &p > 0 %then %substr(&s, %eval(&p + %length(&f) + 2), 1);
    %else 0;
  %end;
  %else 0;
%mend _lk_t;

/*--- data quality -------------------------------------------------------------*/
%macro _lk_dq_role(role, data_end);
  %local i n t f c p lo hi pf tf;
  data _null_;
    set work._lk_rules(where=(role = "&role")) end=e;
    i + 1;
    call symputx(cats('_qi', i), rule_id); call symputx(cats('_qf', i), field);
    call symputx(cats('_qc', i), check);
    p = tranwrd(tranwrd(param, 'DATA_END_YEAR', substr("&data_end", 1, 4)), 'DATA_END', "&data_end");
    call symputx(cats('_qp', i), p);
    if e then call symputx('_qn', i);
  run;
  %let n = &_qn;
  data work._dq_&role(keep=rule_id n_checked n_fail);
    length rule_id $64 _s $64 _d _v _a _b _ok 8;
    array nc[&n] _temporary_;
    array nf[&n] _temporary_;
    if _n_ = 1 then do _i = 1 to &n; nc[_i] = 0; nf[_i] = 0; end;
    %if &&_lkhas_&role = 1 %then %do;
      set work._raw_&role end=eof;
      %do i = 1 %to &n;
        %let f = &&_qf&i; %let c = &&_qc&i; %let p = %superq(_qp&i);
        %if %length(&f) %then %let t = %_lk_t(&role, &f); %else %let t = 0;
        %if &c = table %then %do; nc[&i] = nc[&i] + 1; %end;
        %else %if &c = exists %then %do; nc[&i] = nc[&i] + 1; %end;
        %else %if &t = 0 %then;
        %else %if &c = notnull %then %do;
          nc[&i] = nc[&i] + 1; if missing(&f) then nf[&i] = nf[&i] + 1;
        %end;
        %else %if &c = maxlen and &t = 2 %then %do;
          if not missing(&f) then do; nc[&i] = nc[&i] + 1; if length(strip(&f)) > &p then nf[&i] = nf[&i] + 1; end;
        %end;
        %else %if &c = date %then %do;
          if not missing(&f) then do; nc[&i] = nc[&i] + 1; _d = %lk_dateexpr(&f, &t); if missing(_d) then nf[&i] = nf[&i] + 1; end;
        %end;
        %else %if &c = daterange %then %do;
          %let lo = %sysfunc(inputn(%scan(&p, 1, |), yymmdd10.));
          %let hi = %sysfunc(inputn(%scan(&p, 2, |), yymmdd10.));
          if not missing(&f) then do; _d = %lk_dateexpr(&f, &t);
            if not missing(_d) then do; nc[&i] = nc[&i] + 1; if _d < &lo or _d > &hi then nf[&i] = nf[&i] + 1; end; end;
        %end;
        %else %if &c = ym %then %do;
          if not missing(&f) then do; nc[&i] = nc[&i] + 1;
            _s = compress(%lk_charexpr(&f, &t), '-/ ');
            _ok = prxmatch('/^\d{6}$/', strip(_s));
            if _ok then _ok = (1 <= input(substr(_s, 5, 2), 2.) <= 12);
            if not _ok then nf[&i] = nf[&i] + 1; end;
        %end;
        %else %if &c = intrange or &c = numrange %then %do;
          if not missing(&f) then do; nc[&i] = nc[&i] + 1; _v = %lk_numexpr(&f, &t);
            if missing(_v) then nf[&i] = nf[&i] + 1;
            else if _v < %scan(&p, 1, |) or _v > %scan(&p, 2, |) %if &c = intrange %then or mod(_v, 1) ne 0; then nf[&i] = nf[&i] + 1; end;
        %end;
        %else %if &c = codebook %then %do;
          if not missing(&f) then do; nc[&i] = nc[&i] + 1;
            if index("|&p|", '|' || strip(%lk_charexpr(&f, &t)) || '|') = 0 then nf[&i] = nf[&i] + 1; end;
        %end;
        %else %if &c = order %then %do;
          %let pf = &p; %let tf = %_lk_t(&role, &pf);
          %if &tf > 0 %then %do;
            _a = %lk_dateexpr(&f, &t); _b = %lk_dateexpr(&pf, &tf);
            if not missing(_a) and not missing(_b) then do; nc[&i] = nc[&i] + 1; if _a < _b then nf[&i] = nf[&i] + 1; end;
          %end;
        %end;
      %end;
    %end;
    %else %do; eof = 1; %end;
    if eof then do _i = 1 to &n;
      rule_id = symget(cats('_qi', _i)); n_checked = nc[_i]; n_fail = nf[_i]; output;
    end;
  run;
%mend _lk_dq_role;

%macro lk_dq(data_end=, fail_pct=);
  %local i role;
  %if &LK_FAIL %then %return;
  proc sql noprint;
    select distinct role into :_lkq1-:_lkq99 from work._lk_rules;
    %let _lkqn = &sqlobs;
  quit;
  data work._lk_dqc; length rule_id $64 n_checked n_fail 8; stop; run;
  %do i = 1 %to &_lkqn;
    %let role = &&_lkq&i;
    %_lk_dq_role(&role, &data_end);
    proc append base=work._lk_dqc data=work._dq_&role force; run;
  %end;
  proc sql;
    create table work._lk_dq0 as select r.*, c.n_checked, c.n_fail, coalesce(t1.type, 0) as t, coalesce(t2.type, 0) as tp
      from work._lk_rules r left join work._lk_dqc c on r.rule_id = c.rule_id
      left join work._lk_cols t1 on r.role = t1.role and upcase(r.field) = t1.name
      left join work._lk_cols t2 on r.role = t2.role and upcase(r.param) = t2.name
      order by r.seq;
  quit;
  data work._lk_dq(keep=rule_id table field check severity n_checked n_fail pct_fail status);
    retain rule_id table field check severity n_checked n_fail pct_fail status;
    set work._lk_dq0;
    length status $4;
    has = symgetn(cats('_lkhas_', role));
    cfg = symgetn(cats('_lkcfg_', role));
    hard = 0; skip = 0;
    if missing(n_checked) then n_checked = 0;
    if check = 'table' and cfg = 0 then skip = 1;
    else if check = 'table' then do; if has = 0 then n_checked = 0; n_fail = (has = 0 or n_checked = 0); hard = n_fail; end;
    else if has = 0 then skip = 1;
    else if t = 0 then do;
      if check = 'exists' then do; hard = 1; n_fail = 1; end; else skip = 1;
    end;
    else if check = 'maxlen' and t = 1 then skip = 1;
    else if check = 'order' and tp = 0 then skip = 1;
    if missing(n_checked) then n_checked = 0;
    if missing(n_fail) then n_fail = 0;
    if skip then do; n_checked = 0; n_fail = 0; end;
    if n_checked > 0 then pct_fail = round(100 * n_fail / n_checked, 0.0001);
    else pct_fail = ifn(n_fail > 0 or hard, 100, 0);
    if skip then status = 'SKIP';
    else if hard then status = ifc(severity = 'error', 'FAIL', 'WARN');
    else if n_fail = 0 then status = 'PASS';
    else if severity = 'error' and pct_fail > &fail_pct then status = 'FAIL';
    else status = 'WARN';
  run;
  %let LK_DQ_OVERALL = PASS;
  proc sql noprint;
    select count(*) into :_lkw trimmed from work._lk_dq where status = 'WARN';
    select count(*) into :_lkf trimmed from work._lk_dq where status = 'FAIL';
  quit;
  %if &_lkw > 0 %then %let LK_DQ_OVERALL = WARN;
  %if &_lkf > 0 %then %let LK_DQ_OVERALL = FAIL;
  %lk_check(dq);
%mend lk_dq;

/*--- shared adapter pieces -----------------------------------------------------*/
%macro _lk_codes_prep(drugkind);
  %global _lk_maxl;
  proc sql noprint;
    create table work._lk_drug as select distinct code from work._lk_codes where kind = "&drugkind";
    create table work._lk_dxp as select distinct code as pfx length=32 from work._lk_codes where kind in ('dx', 'dx9');
    select coalesce(max(length(pfx)), 0) into :_lk_maxl trimmed from work._lk_dxp;
  quit;
%mend _lk_codes_prep;

/* dx rows of one claims table: role, date field, setting, list of code fields (first = primary) */
%macro _lk_dx_from(role, datevar, setting, fields, out);
  %local j nf;
  %let nf = %sysfunc(countw(&fields, %str( )));
  data &out(keep=pid date code setting primary vocab);
    if _n_ = 1 then do;
      declare hash cand(dataset: 'work._lk_cand'); cand.definekey('pid'); cand.definedone();
      declare hash p(dataset: 'work._lk_dxp'); p.definekey('pfx'); p.definedone();
    end;
    length pid $64 code pfx $32 setting $1;
    set work._raw_&role(keep=ID &datevar &fields);
    pid = strip(ID);
    if cand.find() = 0;
    date = %lk_dateexpr(&datevar, %_lk_t(&role, &datevar));
    if missing(date) then delete;
    setting = "&setting";
    vocab = ifn(date >= '01JAN2016'd, 10, 9);
    %do j = 1 %to &nf;
      code = upcase(compress(%lk_charexpr(%scan(&fields, &j, %str( )), %_lk_t(&role, %scan(&fields, &j, %str( )))), '. '));
      primary = %eval(&j = 1);
      if code ne '' then do;
        _m = 0;
        do _L = 1 to min(&_lk_maxl, length(code));
          pfx = substr(code, 1, _L);
          if p.find() = 0 then do; _m = 1; leave; end;
        end;
        if _m then output;
      end;
    %end;
  run;
%mend _lk_dx_from;

/*--- NHIRD adapter ---------------------------------------------------------------*/
%macro _lk_key(role);
  catx('|', %lk_charexpr(FEE_YM, %_lk_t(&role, FEE_YM)), %lk_charexpr(APPL_TYPE, %_lk_t(&role, APPL_TYPE)),
       %lk_charexpr(APPL_DATE, %_lk_t(&role, APPL_DATE)), %lk_charexpr(CASE_TYPE, %_lk_t(&role, CASE_TYPE)),
       %lk_charexpr(SEQ_NO, %_lk_t(&role, SEQ_NO)), %lk_charexpr(HOSP_ID, %_lk_t(&role, HOSP_ID)))
%mend _lk_key;

%macro _lk_rx_from(ord, vis, dayfield, datevar=FUNC_DATE, setting=O);
  data work._lk_o_&ord(keep=k code oday);
    if _n_ = 1 then do; declare hash h(dataset: 'work._lk_drug'); h.definekey('code'); h.definedone(); end;
    length code $32 k $400;
    set work._raw_&ord(keep=ORDER_CODE FEE_YM APPL_TYPE APPL_DATE CASE_TYPE SEQ_NO HOSP_ID %if %length(&dayfield) %then &dayfield;);
    code = upcase(strip(ORDER_CODE));
    if h.find() = 0;
    k = %_lk_key(&ord);
    %if %length(&dayfield) %then %do; oday = %lk_numexpr(&dayfield, %_lk_t(&ord, &dayfield)); %end;
    %else %do; oday = .; %end;
  run;
  data work._lk_rx_&ord(keep=pid date code days setting);
    if _n_ = 1 then do;
      declare hash o(dataset: "work._lk_o_&ord", multidata: 'y'); o.definekey('k'); o.definedata('code', 'oday'); o.definedone();
    end;
    length k $400 code $32 pid $64 setting $1;
    set work._raw_&vis(keep=ID &datevar %if &setting = O %then DRUG_DAYS; FEE_YM APPL_TYPE APPL_DATE CASE_TYPE SEQ_NO HOSP_ID);
    setting = "&setting";
    k = %_lk_key(&vis);
    call missing(code, oday);
    rc = o.find();
    if rc = 0 then do;
      pid = strip(ID);
      date = %lk_dateexpr(&datevar, %_lk_t(&vis, &datevar));
      %if &setting = O %then %do; vdays = %lk_numexpr(DRUG_DAYS, %_lk_t(&vis, DRUG_DAYS)); %end;
      %else %do; vdays = 1; %end;
      do while (rc = 0);
        if not missing(oday) and oday > 0 then days = oday;
        else if not missing(vdays) and vdays > 0 then days = vdays;
        else days = 1;
        output;
        rc = o.find_next();
      end;
    end;
  run;
%mend _lk_rx_from;

%macro _lk_vis(role, datevar, setting, out);
  data &out(keep=pid date setting);
    if _n_ = 1 then do; declare hash cand(dataset: 'work._lk_cand'); cand.definekey('pid'); cand.definedone(); end;
    length pid $64 setting $1;
    set work._raw_&role(keep=ID &datevar);
    pid = strip(ID);
    if cand.find() = 0;
    date = %lk_dateexpr(&datevar, %_lk_t(&role, &datevar));
    setting = "&setting";
    if not missing(date);
  run;
%mend _lk_vis;

%macro lk_layer_nhird;
  %if &LK_FAIL %then %return;
  %_lk_codes_prep(nhi);
  data work._lk_codes; set work._lk_codes; output; if kind = 'nhi' then do; kind = 'drug'; output; end; run;
  proc sort data=work._lk_codes nodupkey; by set kind code; run;
  /* outpatient and pharmacy dispensing (setting O); inpatient orders (setting I)
     dated by the admission, which reveal earlier use but never start an index */
  %_lk_rx_from(oo, cd, ORDER_DRUG_DAY);
  %if &_lkhas_go and &_lkhas_gd %then %do; %_lk_rx_from(go, gd, ); %end;
  %if &_lkhas_do %then %do; %_lk_rx_from(do, dd, , datevar=IN_DATE, setting=I); %end;
  data work._lk_rx;
    set work._lk_rx_oo %if &_lkhas_go and &_lkhas_gd %then work._lk_rx_go; %if &_lkhas_do %then work._lk_rx_do;;
    if not missing(date) and pid ne '';
  run;
  proc sort data=work._lk_rx; by pid date code setting descending days; run;
  proc sort data=work._lk_rx nodupkey; by pid date code setting; run;
  proc sql;
    create table work._lk_cand as select distinct pid from work._lk_rx
      where code in (select code from work._lk_codes where kind = 'drug' and set in ('exposure', 'comparator'))
      order by pid;
    delete from work._lk_rx where pid not in (select pid from work._lk_cand);
  quit;
  %_lk_dx_from(cd, FUNC_DATE, O, ICD9CM_CODE ICD9CM_CODE1 ICD9CM_CODE2, work._lk_dx1);
  %_lk_dx_from(dd, IN_DATE, I, ICD9CM_CODE ICD9CM_CODE1 ICD9CM_CODE2 ICD9CM_CODE3 ICD9CM_CODE4, work._lk_dx2);
  data work._lk_dx; set work._lk_dx1 work._lk_dx2; run;
  %_lk_vis(cd, FUNC_DATE, O, work._lk_v1);
  %_lk_vis(dd, IN_DATE, I, work._lk_v2);
  data work._lk_visit; set work._lk_v1 work._lk_v2; run;
  proc sort data=work._lk_visit nodupkey; by pid date setting; run;

  data work._lk_en(keep=pid ym by sx);
    if _n_ = 1 then do; declare hash cand(dataset: 'work._lk_cand'); cand.definekey('pid'); cand.definedone(); end;
    length pid $64 sx $8 _s $32;
    set work._raw_enrol(keep=ID PREM_YM ID_BIRTH_Y ID_S);
    pid = strip(ID);
    if cand.find() = 0;
    _s = compress(%lk_charexpr(PREM_YM, %_lk_t(enrol, PREM_YM)), '-/ ');
    if prxmatch('/^\d{6}$/', strip(_s)) then ym = input(cats(_s, '01'), ?? yymmdd8.); else ym = .;
    if missing(ym) then delete;
    _s = %lk_charexpr(ID_BIRTH_Y, %_lk_t(enrol, ID_BIRTH_Y));
    if prxmatch('/^-?\d+$/', strip(_s)) then by = input(_s, best32.); else by = .;
    sx = %lk_charexpr(ID_S, %_lk_t(enrol, ID_S));
  run;
  data work._lk_de(keep=pid d cause);
    if _n_ = 1 then do; declare hash cand(dataset: 'work._lk_cand'); cand.definekey('pid'); cand.definedone(); end;
    length pid $64 cause $32;
    set work._raw_death(keep=ID D_DATE ICD10);
    pid = strip(ID);
    if cand.find() = 0;
    d = %lk_dateexpr(D_DATE, %_lk_t(death, D_DATE));
    cause = upcase(compress(%lk_charexpr(ICD10, %_lk_t(death, ICD10)), '. '));
    if not missing(d);
  run;
  proc sql;
    create table work._lk_p1 as select pid, min(by) as birth_year, min(ym) as obs_start, max(ym) as ym_max
      from work._lk_en group by pid;
    create table work._lk_p2 as select e.pid, min(input(e.sx, 1.)) as sex
      from work._lk_en e, work._lk_p1 p where e.pid = p.pid and e.ym = p.ym_max and e.sx in ('1', '2') group by e.pid;
    create table work._lk_d1 as select pid, min(d) as death_date from work._lk_de group by pid;
    create table work._lk_d2 as select a.pid, a.death_date, min(b.cause) as death_cause
      from work._lk_d1 a, work._lk_de b where a.pid = b.pid and b.d = a.death_date group by a.pid, a.death_date;
    create table work._lk_person as
      select c.pid, p.birth_year, case when p.pid is null then . else coalesce(s.sex, 9) end as sex,
             p.obs_start, intnx('month', p.ym_max, 0, 'end') as obs_end, d.death_date, d.death_cause
      from work._lk_cand c left join work._lk_p1 p on c.pid = p.pid left join work._lk_p2 s on c.pid = s.pid
           left join work._lk_d2 d on c.pid = d.pid
      order by c.pid;
  quit;
  %lk_check(adapter);
%mend lk_layer_nhird;

/*--- OMOP CDM v5.4 adapter ---------------------------------------------------------*/
%macro lk_layer_omop;
  %if &LK_FAIL %then %return;
  /* ATC prefixes -> ATC concepts -> descendant drug concepts, per code set */
  data work._lk_atc(keep=cid code);
    length cid code $32;
    set work._raw_concept(keep=concept_id concept_code vocabulary_id);
    if strip(vocabulary_id) = 'ATC';
    cid = %lk_charexpr(concept_id, %_lk_t(concept, concept_id));
    code = upcase(strip(concept_code));
  run;
  data work._lk_anc(keep=anc des);
    length anc des $32;
    set work._raw_concept_ancestor(keep=ancestor_concept_id descendant_concept_id);
    anc = %lk_charexpr(ancestor_concept_id, %_lk_t(concept_ancestor, ancestor_concept_id));
    des = %lk_charexpr(descendant_concept_id, %_lk_t(concept_ancestor, descendant_concept_id));
  run;
  proc sql;
    create table work._lk_setatc as
      select distinct s.set, a.cid from work._lk_codes s, work._lk_atc a
      where s.kind = 'atc' and length(a.code) >= length(s.code) and substr(a.code, 1, length(s.code)) = s.code;
    create table work._lk_codes2 as
      select set, 'drug' as kind length=12, cid as code length=32 from work._lk_setatc
      union
      select s.set, 'drug' as kind length=12, ca.des as code length=32 from work._lk_setatc s, work._lk_anc ca
      where ca.anc = s.cid;
  quit;
  data work._lk_codes; set work._lk_codes work._lk_codes2; run;
  proc sort data=work._lk_codes nodupkey; by set kind code; run;
  %_lk_codes_prep(drug);
  data work._lk_rx0(keep=pid date code days setting);
    if _n_ = 1 then do; declare hash h(dataset: 'work._lk_drug'); h.definekey('code'); h.definedone(); end;
    length pid $64 code $32 setting $1;
    setting = 'O';
    set work._raw_drug_exposure(keep=person_id drug_concept_id drug_exposure_start_date days_supply
        %if %_lk_t(drug_exposure, drug_exposure_end_date) > 0 %then drug_exposure_end_date;);
    code = %lk_charexpr(drug_concept_id, %_lk_t(drug_exposure, drug_concept_id));
    if h.find() = 0;
    pid = %lk_charexpr(person_id, %_lk_t(drug_exposure, person_id));
    date = %lk_dateexpr(drug_exposure_start_date, %_lk_t(drug_exposure, drug_exposure_start_date));
    %if %_lk_t(drug_exposure, drug_exposure_end_date) > 0 %then %do;
      ed = %lk_dateexpr(drug_exposure_end_date, %_lk_t(drug_exposure, drug_exposure_end_date));
    %end;
    %else %do; ed = .; %end;
    ds = %lk_numexpr(days_supply, %_lk_t(drug_exposure, days_supply));
    if not missing(ds) and ds > 0 then days = ds;
    else if not missing(ed) and ed >= date then days = ed - date + 1;
    else days = 1;
    if not missing(date);
  run;
  proc sql;
    create table work._lk_cand as select distinct pid from work._lk_rx0
      where code in (select code from work._lk_codes where kind = 'drug' and set in ('exposure', 'comparator'))
      order by pid;
    create table work._lk_rx as select * from work._lk_rx0 where pid in (select pid from work._lk_cand);
  quit;
  proc sort data=work._lk_rx; by pid date code descending days; run;
  proc sort data=work._lk_rx nodupkey; by pid date code; run;

  data work._lk_vo(keep=vid pid date setting);
    length vid pid $64 setting $1;
    set work._raw_visit_occurrence(keep=visit_occurrence_id person_id visit_concept_id visit_start_date);
    vid = %lk_charexpr(visit_occurrence_id, %_lk_t(visit_occurrence, visit_occurrence_id));
    pid = %lk_charexpr(person_id, %_lk_t(visit_occurrence, person_id));
    setting = ifc(%lk_charexpr(visit_concept_id, %_lk_t(visit_occurrence, visit_concept_id)) in ('9201', '262'), 'I', 'O');
    date = %lk_dateexpr(visit_start_date, %_lk_t(visit_occurrence, visit_start_date));
  run;
  data work._lk_icdv(keep=cid vocab);
    length cid $32;
    set work._raw_concept(keep=concept_id vocabulary_id);
    cid = %lk_charexpr(concept_id, %_lk_t(concept, concept_id));
    if strip(vocabulary_id) = 'ICD9CM' then do; vocab = 9; output; end;
  run;
  data work._lk_dx(keep=pid date code setting primary vocab);
    if _n_ = 1 then do;
      declare hash cand(dataset: 'work._lk_cand'); cand.definekey('pid'); cand.definedone();
      declare hash p(dataset: 'work._lk_dxp'); p.definekey('pfx'); p.definedone();
      declare hash v(dataset: 'work._lk_vo(keep=vid setting)'); v.definekey('vid'); v.definedata('setting'); v.definedone();
      declare hash nine(dataset: 'work._lk_icdv'); nine.definekey('cid'); nine.definedata('vocab'); nine.definedone();
    end;
    length pid vid $64 code pfx cid $32 setting $1;
    set work._raw_condition_occurrence(keep=person_id condition_start_date condition_source_value
        condition_status_concept_id visit_occurrence_id
        %if %_lk_t(condition_occurrence, condition_source_concept_id) > 0 %then condition_source_concept_id;);
    pid = %lk_charexpr(person_id, %_lk_t(condition_occurrence, person_id));
    if cand.find() = 0;
    date = %lk_dateexpr(condition_start_date, %_lk_t(condition_occurrence, condition_start_date));
    code = upcase(compress(%lk_charexpr(condition_source_value, %_lk_t(condition_occurrence, condition_source_value)), '. '));
    vid = %lk_charexpr(visit_occurrence_id, %_lk_t(condition_occurrence, visit_occurrence_id));
    setting = 'O'; if v.find() ne 0 then setting = 'O';
    primary = (%lk_charexpr(condition_status_concept_id, %_lk_t(condition_occurrence, condition_status_concept_id)) = '32902');
    vocab = 10;
    %if %_lk_t(condition_occurrence, condition_source_concept_id) > 0 %then %do;
      cid = %lk_charexpr(condition_source_concept_id, %_lk_t(condition_occurrence, condition_source_concept_id));
      if nine.find() ne 0 then vocab = 10;
    %end;
    if missing(date) or code = '' then delete;
    _m = 0;
    do _L = 1 to min(&_lk_maxl, length(code));
      pfx = substr(code, 1, _L);
      if p.find() = 0 then do; _m = 1; leave; end;
    end;
    if _m;
  run;
  data work._lk_visit(keep=pid date setting);
    if _n_ = 1 then do; declare hash cand(dataset: 'work._lk_cand'); cand.definekey('pid'); cand.definedone(); end;
    set work._lk_vo;
    if cand.find() = 0 and not missing(date);
  run;
  proc sort data=work._lk_visit nodupkey; by pid date setting; run;

  data work._lk_pe(keep=pid birth_year sex);
    length pid $64 g $16;
    set work._raw_person(keep=person_id year_of_birth gender_concept_id);
    pid = %lk_charexpr(person_id, %_lk_t(person, person_id));
    birth_year = %lk_numexpr(year_of_birth, %_lk_t(person, year_of_birth));
    g = %lk_charexpr(gender_concept_id, %_lk_t(person, gender_concept_id));
    sex = ifn(g = '8507', 1, ifn(g = '8532', 2, 9));
  run;
  data work._lk_op(keep=pid s e);
    length pid $64;
    set work._raw_observation_period(keep=person_id observation_period_start_date observation_period_end_date);
    pid = %lk_charexpr(person_id, %_lk_t(observation_period, person_id));
    s = %lk_dateexpr(observation_period_start_date, %_lk_t(observation_period, observation_period_start_date));
    e = %lk_dateexpr(observation_period_end_date, %_lk_t(observation_period, observation_period_end_date));
    if not missing(s) and not missing(e);
  run;
  data work._lk_de(keep=pid d cause);
    length pid $64 cause $32;
    set work._raw_death(keep=person_id death_date %if %_lk_t(death, cause_source_value) > 0 %then cause_source_value;);
    pid = %lk_charexpr(person_id, %_lk_t(death, person_id));
    d = %lk_dateexpr(death_date, %_lk_t(death, death_date));
    %if %_lk_t(death, cause_source_value) > 0 %then %do;
      cause = upcase(compress(%lk_charexpr(cause_source_value, %_lk_t(death, cause_source_value)), '. '));
    %end;
    %else %do; cause = ''; %end;
    if not missing(d);
  run;
  proc sql;
    create table work._lk_o1 as select pid, min(s) as obs_start, max(e) as obs_end from work._lk_op group by pid;
    create table work._lk_d1 as select pid, min(d) as death_date from work._lk_de group by pid;
    create table work._lk_d2 as select a.pid, a.death_date, min(b.cause) as death_cause
      from work._lk_d1 a, work._lk_de b where a.pid = b.pid and b.d = a.death_date group by a.pid, a.death_date;
    create table work._lk_person as
      select c.pid, p.birth_year, case when p.pid is null then . else p.sex end as sex,
             o.obs_start, o.obs_end, d.death_date, d.death_cause
      from work._lk_cand c left join work._lk_pe p on c.pid = p.pid left join work._lk_o1 o on c.pid = o.pid
           left join work._lk_d2 d on c.pid = d.pid
      order by c.pid;
  quit;
  %lk_check(adapter);
%mend lk_layer_omop;
