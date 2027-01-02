/*===========================================================================
  Study Lock-in - SAS library: utilities
  Frozen code. Reads parameters only from study.cfg and site.cfg.
  ASCII only: SAS sessions in DBCS encodings would mangle anything else.
  Failure model: every stage macro returns at once when LK_FAIL=1. A failing
  DATA or PROC step is caught by %lk_check, which records SYSERRORTEXT,
  restores OBS=MAX and clears SYSCC so the failure report can still be written.
 ===========================================================================*/

%global LK_LIB_VERSION LK_FAIL LK_STAGE LK_MSG LK_FAULT LK_ROOT LK_RUNDIR LK_KVERR;
%let LK_LIB_VERSION = 1.0.2;

%macro lk_init;
  %let LK_FAIL = 0;
  %let LK_STAGE = site;
  %let LK_MSG = ;
  %let LK_FAULT = none;
  options nosyntaxcheck obs=max nonotes nosource nosource2 nomprint nosymbolgen nomlogic
          missing=. validvarname=v7 compress=char;
  ods listing close;
  ods results off;
  ods graphics off;
  data work._lk_steps;
    length step $120 status $12 at_utc $20;
    stop;
  run;
%mend lk_init;

/* record a failure from the last step, if any */
%macro lk_check(stage);
  %if &LK_FAIL = 0 and &syscc > 4 %then %do;
    %let LK_FAIL = 1;
    %let LK_STAGE = &stage;
    %let LK_MSG = %superq(syserrortext);
    %if %length(&LK_MSG) = 0 %then %let LK_MSG = SAS step failed with condition code &syscc;
  %end;
  %if &syscc > 4 %then %do;
    options obs=max nosyntaxcheck;
    %let syscc = 0;
  %end;
%mend lk_check;

/* refuse with a message of our own; the text comes through a macro variable */
%macro lk_refuse(stage, mvar);
  %if &LK_FAIL = 0 %then %do;
    %let LK_FAIL = 1;
    %let LK_STAGE = &stage;
    %let LK_MSG = %superq(&mvar);
  %end;
%mend lk_refuse;

%macro lk_now(mvar);
  %global &mvar;
  data _null_;
    t = datetime() - coalesce(tzoneoff(), 0);
    call symputx("&mvar", put(datepart(t), yymmdd10.) || 'T' || put(timepart(t), tod8.) || 'Z', 'G');
  run;
%mend lk_now;

%macro lk_step(name, status=ok);
  %local _t;
  %lk_now(_lk_t);
  data work._lk_s1;
    length step $120 status $12 at_utc $20;
    step = "&name"; status = "&status"; at_utc = "&_lk_t";
  run;
  proc append base=work._lk_steps data=work._lk_s1; run;
%mend lk_step;

/* Self-test: site.cfg fault_injection = <step> makes that step fail with a
   genuine SAS error, to confirm that a failure releases nothing but a report. */
%macro lk_fault(step);
  %if %upcase(&LK_FAULT) = %upcase(&step) %then %do;
    data _null_;
      set work.lk_fault_injected_at_this_step;
    run;
  %end;
%mend lk_fault;

/*--- key = value file -> dataset (key, value) ----------------------------*/
%macro lk_read_kv(path=, out=, what=);
  %let LK_KVERR = ;
  %if %sysfunc(fileexist(%superq(path))) = 0 %then %do;
    %let LK_KVERR = &what file not found;
    %return;
  %end;
  data &out(keep=key value);
    length key $64 value $32767 ln $32767;
    infile "%superq(path)" lrecl=1000000 truncover termstr=lf length=reclen end=eof;
    input ln $char32767.;
    if reclen > 32767 then do;
      call symputx('LK_KVERR', catx(' ', "&what line", _n_, 'is longer than 32767 characters'));
      stop;
    end;
    ln = strip(compress(ln, '0D'x));
    if ln = '' or substr(ln, 1, 1) = '#' then delete;
    eq = index(ln, '=');
    if eq < 2 then do;
      call symputx('LK_KVERR', catx(' ', "&what line", _n_, 'is not key = value'));
      stop;
    end;
    key = lowcase(strip(substr(ln, 1, eq - 1)));
    if eq < length(ln) then value = strip(substr(ln, eq + 1)); else value = '';
  run;
  %if %length(&LK_KVERR) = 0 %then %do;
    proc sql noprint;
      select key into :_lk_dup trimmed from &out group by key having count(*) > 1;
    quit;
    %if &sqlobs > 0 %then %let LK_KVERR = &what key &_lk_dup appears twice;
  %end;
%mend lk_read_kv;

/* every key of a kv dataset -> global macro variables <prefix><key with . -> _> */
%macro lk_kv_to_macro(ds, prefix);
  data _null_;
    set &ds;
    call symputx(cats("&prefix", translate(strip(key), '_', '.')), value, 'G');
  run;
%mend lk_kv_to_macro;

/* value of a key in a kv dataset, or a default */
%macro lk_kv(ds, key, mvar, default=);
  %global &mvar;
  %let &mvar = &default;
  data _null_;
    set &ds(where=(key = "&key"));
    call symputx("&mvar", value, 'G');
  run;
%mend lk_kv;

%macro lk_nwords(list);
  %sysfunc(countw(%superq(list), %str( )))
%mend lk_nwords;

/*--- JSON writing ------------------------------------------------------------
  %lk_json_open(file)            {  and the scalar members given by %lk_json_kv
  %lk_json_kv(file, name, mvar, num=0, comma=1)
  %lk_json_table(file, ds, name, comma=1)   "name": [ {..}, .. ]
  %lk_json_close(file)           }
 ---------------------------------------------------------------------------*/
%macro lk_json_open(file);
  data _null_;
    file "%superq(file)" lrecl=32767 termstr=lf;
    put '{';
  run;
%mend lk_json_open;

%macro lk_json_close(file);
  data _null_;
    file "%superq(file)" mod lrecl=32767 termstr=lf;
    put '}';
  run;
%mend lk_json_close;

%macro lk_json_kv(file, name, mvar, num=0, comma=1);
  data _null_;
    file "%superq(file)" mod lrecl=32767 termstr=lf;
    length v $32767 s $32767;
    v = symget("&mvar");
    if &num = 1 then do;
      if strip(v) = '' or strip(v) = '.' then v = 'null';
      else v = strip(v);
    end;
    else v = cats('"', tranwrd(tranwrd(strip(v), '\', '\\'), '"', '\"'), '"');
    s = cats('  "', "&name", '": ', v);
    if &comma = 1 then s = cats(s, ',');
    put s;
  run;
%mend lk_json_kv;

%macro lk_json_table(file, ds, name, comma=1);
  %local i n;
  proc contents data=&ds out=work._lk_cols(keep=name type varnum) noprint; run;
  proc sort data=work._lk_cols; by varnum; run;
  data _null_;
    set work._lk_cols end=e;
    call symputx(cats('_lkjc', _n_), name);
    call symputx(cats('_lkjt', _n_), type);
    if e then call symputx('_lkjn', _n_);
  run;
  %let n = &_lkjn;
  data _null_;
    file "%superq(file)" mod lrecl=32767 termstr=lf;
    put "  ""&name"": [";
  run;
  data _null_;
    file "%superq(file)" mod lrecl=32767 termstr=lf;
    set &ds end=eof;
    length _s _v $32767;
    _s = '    {';
    %do i = 1 %to &n;
      %if &&_lkjt&i = 1 %then %do;
        if missing(&&_lkjc&i) then _v = 'null';
        else if &&_lkjc&i = round(&&_lkjc&i) and abs(&&_lkjc&i) < 1e15 then _v = strip(put(&&_lkjc&i, 20.));
        else _v = strip(put(&&_lkjc&i, best16.));
        if substr(_v, 1, 1) = '.' then _v = cats('0', _v);
        if substr(_v, 1, 2) = '-.' then _v = cats('-0', substr(_v, 2));
      %end;
      %else %do;
        %if %upcase(&&_lkjc&i)=STATUS %then %do;
          if missing(&&_lkjc&i) then _v = 'null';
          else _v = cats('"', tranwrd(tranwrd(strip(&&_lkjc&i), '\', '\\'), '"', '\"'), '"');
        %end;
        %else %do;
          _v = cats('"', tranwrd(tranwrd(strip(&&_lkjc&i), '\', '\\'), '"', '\"'), '"');
        %end;
      %end;
      _s = catx(%if &i = 1 %then ''; %else ', ';, _s, cats('"', "&&_lkjc&i", '": ', _v));
    %end;
    _s = cats(_s, '}');
    if not eof then _s = cats(_s, ',');
    put _s;
  run;
  data _null_;
    file "%superq(file)" mod lrecl=32767 termstr=lf;
    %if &comma = 1 %then %do; put '  ],'; %end;
    %else %do; put '  ]'; %end;
  run;
%mend lk_json_table;

/* text expression that turns a claims date field (char YYYYMMDD / YYYY-MM-DD,
   or numeric: a SAS date, or YYYYMMDD held as a number) into a SAS date */
%macro lk_dateexpr(var, type);
  %if &type = 2 %then
    ifn(prxmatch('/^\d{8}$/', compress(&var, '-/ ')), input(compress(&var, '-/ '), ?? yymmdd8.), .);
  %else
    ifn(&var > 10000000, input(put(&var, 8.), ?? yymmdd8.), &var);
%mend lk_dateexpr;
%macro lk_numexpr(var, type);
  %if &type = 2 %then input(strip(&var), ?? best32.);
  %else &var;
%mend lk_numexpr;
%macro lk_charexpr(var, type);
  %if &type = 2 %then strip(&var);
  %else strip(put(&var, best16.));
%mend lk_charexpr;
