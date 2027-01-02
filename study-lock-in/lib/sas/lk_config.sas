/*===========================================================================
  Study Lock-in - SAS library: study.cfg
  Reads config/study.cfg, validates it against designs/<design>.keys (the
  same specification the R gatekeeper uses), and publishes:
    macro variables  C_<key, dots as underscores>   e.g. C_ps_methods
    work._lk_cfg     key, value
    work._lk_codes   set, kind (dx dx9 atc nhi), code  - every code list
 ===========================================================================*/

%global LK_DESIGN _lk_cmsg;

%macro lk_config(root=);
  %if &LK_FAIL %then %return;
  %let _lk_cmsg = ;
  %lk_read_kv(path=%superq(root)/config/study.cfg, out=work._lk_cfg, what=study.cfg);
  %if %length(&LK_KVERR) %then %do; %let _lk_cmsg = &LK_KVERR; %lk_refuse(config, _lk_cmsg); %return; %end;
  %lk_kv(work._lk_cfg, design, LK_DESIGN);
  %let LK_DESIGN = %lowcase(&LK_DESIGN);
  %if %length(&LK_DESIGN) = 0 or %sysfunc(fileexist(%superq(root)/designs/&LK_DESIGN..keys)) = 0 %then %do;
    %let _lk_cmsg = design &LK_DESIGN is not in this package;
    %lk_refuse(config, _lk_cmsg); %return;
  %end;
  %lk_kv(work._lk_cfg, exclusions, _lk_excl);
  %lk_kv(work._lk_cfg, covariates, _lk_covs);

  data work._lk_spec(keep=key type fam seq);
    length ln $512 key $64 type $200;
    infile "%superq(root)/designs/&LK_DESIGN..keys" lrecl=512 truncover termstr=lf;
    input ln $char512.;
    ln = strip(compress(ln, '0D'x));
    if ln = '' or substr(ln, 1, 1) = '#' then delete;
    key = scan(ln, 1, '|'); type = scan(ln, 2, '|');
    fam = (index(key, '<x>') > 0);
    seq + 1;
  run;

  data work._lk_known(keep=key type fam famkey member seq);
    set work._lk_spec;
    length members $32767 member $64 famkey $64 base $64;
    if not fam then do; famkey = ''; member = ''; output; end;
    else do;
      if scan(key, 1, '.') = 'excl' then members = symget('_lk_excl'); else members = symget('_lk_covs');
      famkey = scan(key, 1, '.');
      base = key;
      do i = 1 to countw(members, ' ');
        member = scan(members, i, ' ');
        key = tranwrd(base, '<x>', strip(member));
        output;
      end;
    end;
  run;

  data _null_;
    if _n_ = 1 then do;
      declare hash c(dataset: 'work._lk_cfg');
      c.definekey('key'); c.definedata('value'); c.definedone();
    end;
    set work._lk_known end=eof;
    length value $32767 m $400 v $32767 t $200 mem $64 k2 $64 v2 $32767;
    retain m '';
    if m ne '' then return;
    /* family member names */
    if fam and not prxmatch('/^[a-z][a-z0-9_]{0,15}$/', strip(member)) then do;
      m = 'name ' || strip(member) || ' in ' || ifc(famkey = 'excl', 'exclusions', 'covariates') ||
          ' is not a lower-case identifier of up to 16 characters';
      goto done;
    end;
    value = ''; found = (c.find() = 0);
    if not fam then do;
      if not found then do; m = 'required key ' || strip(key) || ' is missing'; goto done; end;
      if strip(value) = '' and type not in ('text', 'codes', 'list') then do; m = 'key ' || strip(key) || ' is empty'; goto done; end;
    end;
    if found and strip(value) ne '' then do;
      v = strip(value); t = strip(type); ok = 1;
      if t = 'int' then ok = prxmatch('/^-?\d+$/', strip(v));
      else if t = 'num' then ok = not missing(input(v, ?? best32.));
      else if t = 'date' then ok = prxmatch('/^\d{4}-\d{2}-\d{2}$/', strip(v)) and not missing(input(v, ?? yymmdd10.));
      else if t = 'id' then ok = prxmatch('/^[A-Za-z0-9._-]+$/', strip(v));
      else if t = 'yesno' then ok = v in ('yes', 'no');
      else if t = 'window' then do;
        ok = prxmatch('/^-?\d+\s+-?\d+$/', strip(v));
        if ok then ok = (input(scan(v, 1, ' '), best32.) <= input(scan(v, 2, ' '), best32.));
      end;
      else if t = 'codes' then ok = prxmatch('/^[A-Za-z0-9. -]+$/', strip(v));
      else if t = 'list' then ok = prxmatch('/^[A-Za-z0-9_ ]+$/', strip(v));
      else if substr(t, 1, 5) = 'enum:' then ok = index(',' || strip(substr(t, 6)) || ',', ',' || strip(v) || ',') > 0;
      if not ok then do; m = 'key ' || strip(key) || ': value does not match type ' || strip(t); goto done; end;
    end;
    /* family constraints, checked once per member on its label row */
    if fam and scan(key, -1, '.') = 'label' then do;
      mem = strip(member);
      if famkey = 'excl' then do;
        k2 = 'excl.' || strip(mem) || '.window';
        if c.find(key: k2) ne 0 then do; m = strip(k2) || ' is missing'; goto done; end;
        nc = 0;
        k2 = 'excl.' || strip(mem) || '.dx';  if c.find(key: k2) = 0 then nc + countw(value, ' ');
        k2 = 'excl.' || strip(mem) || '.dx9'; if c.find(key: k2) = 0 then nc + countw(value, ' ');
        if nc = 0 then do; m = 'exclusion ' || strip(mem) || ' has no codes'; goto done; end;
      end;
      else do;
        k2 = 'cov.' || strip(mem) || '.type';
        if c.find(key: k2) ne 0 then do; m = strip(k2) || ' is missing'; goto done; end;
        ty = strip(value);
        k2 = 'cov.' || strip(mem) || '.window';
        if ty in ('dx', 'drug', 'n_op_visits', 'n_ip_admissions', 'any_ip_admission') and c.find(key: k2) ne 0 then do;
          m = strip(k2) || ' is missing'; goto done;
        end;
        nc = 0;
        if ty = 'dx' then do;
          k2 = 'cov.' || strip(mem) || '.dx';  if c.find(key: k2) = 0 then nc + countw(value, ' ');
          k2 = 'cov.' || strip(mem) || '.dx9'; if c.find(key: k2) = 0 then nc + countw(value, ' ');
          if nc = 0 then do; m = 'covariate ' || strip(mem) || ' has no diagnosis codes'; goto done; end;
        end;
        if ty = 'drug' then do;
          k2 = 'cov.' || strip(mem) || '.nhi'; if c.find(key: k2) = 0 then nc + countw(value, ' ');
          k2 = 'cov.' || strip(mem) || '.atc'; if c.find(key: k2) = 0 then nc + countw(value, ' ');
          if nc = 0 then do; m = 'covariate ' || strip(mem) || ' has no drug codes'; goto done; end;
        end;
      end;
    end;
    return;
  done:
    call symputx('_lk_cmsg', m);
  run;
  %if %length(%superq(_lk_cmsg)) %then %do; %lk_refuse(config, _lk_cmsg); %return; %end;

  proc sql noprint;
    select key into :_lk_unk trimmed from work._lk_cfg where key not in (select key from work._lk_known) order by key;
  quit;
  %if &sqlobs > 0 %then %do; %let _lk_cmsg = unknown key &_lk_unk; %lk_refuse(config, _lk_cmsg); %return; %end;

  %lk_kv_to_macro(work._lk_cfg, C_);
  data _null_;
    length m $200;
    do i = 1 to countw(symget('C_estimands'), ' ');
      if scan(symget('C_estimands'), i, ' ') not in ('ITT', 'PP') then m = 'estimands must be ITT and/or PP';
    end;
    do i = 1 to countw(symget('C_ps_methods'), ' ');
      if scan(symget('C_ps_methods'), i, ' ') not in ('match', 'iptw') then m = 'ps.methods must be match and/or iptw';
    end;
    if input(symget('C_study_start'), yymmdd10.) > input(symget('C_study_end'), yymmdd10.) then m = 'study_start is after study_end';
    if input(symget('C_study_end'), yymmdd10.) > input(symget('C_data_end'), yymmdd10.) then m = 'study_end is after data_end';
    if input(symget('C_min_cell'), best32.) < 1 then m = 'min_cell must be at least 1';
    limit = input(strip(symget('C_smd_threshold')), ?? best32.);
    if not prxmatch('/^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$/', strip(symget('C_smd_threshold')))
       or missing(limit) or limit < 0 then m = 'smd_threshold must be a finite non-negative number';
    if m ne '' then call symputx('_lk_cmsg', m);
  run;
  %if %length(%superq(_lk_cmsg)) %then %do; %lk_refuse(config, _lk_cmsg); %return; %end;

  data work._lk_codes(keep=set kind code);
    set work._lk_cfg;
    length set $64 kind $12 code $32;
    kind = scan(key, -1, '.');
    if kind in ('dx', 'dx9', 'atc', 'nhi') and countw(key, '.') >= 2 then do;
      set = substr(key, 1, length(key) - length(kind) - 1);
      do i = 1 to countw(value, ' ');
        code = upcase(compress(scan(value, i, ' '), '. '));
        if code ne '' then output;
      end;
    end;
  run;
  proc sort data=work._lk_codes nodupkey; by set kind code; run;
  %lk_check(config);
%mend lk_config;
