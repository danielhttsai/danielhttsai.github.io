/*===========================================================================
  Study Lock-in - SAS library: package verification
  The package is refused unless (1) LOCK.json hashes to the value registered
  for this study, (2) MANIFEST.sha256 hashes to the value LOCK.json records,
  (3) every file in the manifest is present with its recorded hash, (4) no
  unlisted file sits in a code or parameter folder, and (5) the protocol annex
  cites the hash of the configuration being run. Mirrors r/lk_verify.R.
 ===========================================================================*/

%global LK_LOCKSHA LK_MANSHA LK_CFGSHA LK_NFILES LK_LOCKID LK_PROTOFILE _lk_vmsg;

%macro _lk_vfail(text);
  %let _lk_vmsg = &text;
  %lk_refuse(verify, _lk_vmsg);
%mend _lk_vfail;

%macro lk_listfiles(root, dirs, out);
  %let _lk_lroot = %superq(root);
  data &out(keep=rel);
    length rel sub dir full $1024 name $512 root $2048;
    array qd[20000] $1024 _temporary_;
    root = symget('_lk_lroot');
    nq = 0;
    do i = 1 to countw("&dirs", ' ');
      nq + 1; qd[nq] = scan("&dirs", i, ' ');
    end;
    h = 1;
    do while (h <= nq);
      dir = qd[h]; h + 1;
      full = strip(root) || '/' || strip(dir);
      rc = filename('_lkd', full);
      did = dopen('_lkd');
      if did > 0 then do;
        do j = 1 to dnum(did);
          name = dread(did, j);
          sub = strip(dir) || '/' || strip(name);
          rc2 = filename('_lkc', strip(root) || '/' || strip(sub));
          cid = dopen('_lkc');
          if cid > 0 then do; rc3 = dclose(cid); nq + 1; qd[nq] = sub; end;
          else do; rel = sub; output; end;
          rc2 = filename('_lkc');
        end;
        rc = dclose(did);
      end;
      rc = filename('_lkd');
    end;
    stop;
  run;
%mend lk_listfiles;

/* add variable ACT (actual SHA-256) to a dataset holding relative paths in PATH */
%macro lk_hash_rows(ds, root);
  %local i n;
  %let _lk_hroot = %superq(root);
  %if &LK_HASHFN = HASHING_FILE %then %do;
    data &ds;
      set &ds;
      length act $64 _p $2048;
      _p = strip(symget('_lk_hroot')) || '/' || strip(path);
      if fileexist(_p) then act = lowcase(hashing_file('SHA256', _p, 0)); else act = '';
      drop _p;
    run;
  %end;
  %else %do;
    data _null_;
      set &ds nobs=nn;
      call symputx(cats('_lkp', _n_), path);
      call symputx('_lkpn', nn);
    run;
    %let n = &_lkpn;
    %do i = 1 %to &n;
      %lk_sha256(%superq(root)/&&_lkp&i, _lkh&i);
    %end;
    data &ds;
      set &ds;
      length act $64;
      act = symget(cats('_lkh', _n_));
    run;
  %end;
%mend lk_hash_rows;

%macro lk_verify(root=, expected=);
  %local exp ok;
  %let LK_LOCKID = unverified;
  %let LK_NFILES = 0;
  %let _lk_vmsg = ;
  %if %sysfunc(fileexist(%superq(root)/LOCK.json)) = 0 %then %do; %_lk_vfail(LOCK.json is missing); %return; %end;
  %if %sysfunc(fileexist(%superq(root)/MANIFEST.sha256)) = 0 %then %do; %_lk_vfail(MANIFEST.sha256 is missing); %return; %end;
  %let exp = %lowcase(%sysfunc(strip(%superq(expected))));
  data _null_;
    ok = prxmatch('/^[0-9a-f]{64}$/', strip(symget('exp')));
    call symputx('ok', ok);
  run;
  %if &ok = 0 %then %do; %_lk_vfail(site.cfg expected_lock_sha256 is not a SHA-256 value); %return; %end;

  %lk_sha256(%superq(root)/LOCK.json, LK_LOCKSHA);
  %if "&LK_LOCKSHA" ne "&exp" %then %do;
    %_lk_vfail(LOCK.json SHA-256 &LK_LOCKSHA does not match the registered lock &exp); %return;
  %end;

  data work._lk_lock(keep=key value);
    length key $64 value $1024 ln $2048;
    retain rx;
    if _n_ = 1 then rx = prxparse('/^\s*"([a-z0-9_]+)"\s*:\s*"?([^",]*)"?,?\s*$/');
    infile "%superq(root)/LOCK.json" lrecl=2048 truncover termstr=lf;
    input ln $char2048.;
    ln = compress(ln, '0D'x);
    if prxmatch(rx, ln) then do;
      key = prxposn(rx, 1, ln); value = prxposn(rx, 2, ln); output;
    end;
  run;
  %lk_kv(work._lk_lock, kind, _lk_kind);
  %lk_kv(work._lk_lock, lock_id, LK_LOCKID, default=unverified);
  %lk_kv(work._lk_lock, manifest_sha256, _lk_lman);
  %lk_kv(work._lk_lock, config_sha256, _lk_lcfg);
  %lk_kv(work._lk_lock, protocol_file, LK_PROTOFILE);
  %lk_kv(work._lk_lock, protocol_sha256, _lk_lprot);
  %if "%superq(_lk_kind)" ne "study-lockin-lock" %then %do;
    %let LK_LOCKID = unverified;
    %_lk_vfail(LOCK.json is not a Study Lock-in lock record); %return;
  %end;

  %lk_sha256(%superq(root)/MANIFEST.sha256, LK_MANSHA);
  %if "&LK_MANSHA" ne "&_lk_lman" %then %do; %_lk_vfail(MANIFEST.sha256 does not match the hash in LOCK.json); %return; %end;

  %let _lk_badman = 0;
  data work._lk_man(keep=exp path);
    length exp $64 path $1024 ln $2048;
    infile "%superq(root)/MANIFEST.sha256" lrecl=2048 truncover termstr=lf;
    input ln $char2048.;
    ln = compress(ln, '0D'x);
    if ln = '' then delete;
    exp = substr(ln, 1, 64);
    if not prxmatch('/^[0-9a-f]{64}$/', exp) or substr(ln, 65, 2) ne '  ' then call symputx('_lk_badman', 1);
    path = substr(ln, 67);
  run;
  %if &_lk_badman = 1 %then %do; %_lk_vfail(MANIFEST.sha256 is malformed); %return; %end;
  %lk_hash_rows(work._lk_man, %superq(root));
  data _null_;
    set work._lk_man;
    length m $1024;
    if act = '' then m = 'file in the lock is missing: ' || strip(path);
    else if act ne exp then m = 'file changed since lock: ' || strip(path) || ' (expected ' || strip(exp) || ', found ' || strip(act) || ')';
    if m ne '' then do; call symputx('_lk_vmsg', m); stop; end;
  run;
  %if %length(%superq(_lk_vmsg)) > 0 %then %do; %lk_refuse(verify, _lk_vmsg); %return; %end;
  proc sql noprint; select count(*) into :LK_NFILES trimmed from work._lk_man; quit;

  %lk_listfiles(%superq(root), config protocol designs dq sas r, work._lk_present);
  proc sql noprint;
    select rel into :_lk_extra trimmed from work._lk_present
      where rel not in (select path from work._lk_man) order by rel;
  quit;
  %if &sqlobs > 0 %then %do;
    %let _lk_vmsg = file not in the lock: %superq(_lk_extra);
    %lk_refuse(verify, _lk_vmsg); %return;
  %end;

  %lk_sha256(%superq(root)/config/study.cfg, LK_CFGSHA);
  %if "&LK_CFGSHA" ne "&_lk_lcfg" %then %do; %_lk_vfail(config/study.cfg does not match the hash in LOCK.json); %return; %end;
  %lk_sha256(%superq(root)/%superq(LK_PROTOFILE), _lk_prot);
  %if "&_lk_prot" ne "&_lk_lprot" %then %do; %_lk_vfail(the protocol does not match the hash in LOCK.json); %return; %end;
  %if %sysfunc(fileexist(%superq(root)/protocol/analysis_parameters.md)) = 0 %then %do;
    %_lk_vfail(protocol/analysis_parameters.md is missing); %return;
  %end;
  %let _lk_cites = 0;
  data _null_;
    length ln $32767;
    infile "%superq(root)/protocol/analysis_parameters.md" lrecl=32767 truncover termstr=lf end=eof;
    input ln $char32767.;
    if index(ln, "config/study.cfg SHA-256: &LK_CFGSHA") then call symputx('_lk_cites', 1);
  run;
  %if &_lk_cites = 0 %then %do; %_lk_vfail(the protocol annex does not cite the hash of config/study.cfg); %return; %end;
%mend lk_verify;
