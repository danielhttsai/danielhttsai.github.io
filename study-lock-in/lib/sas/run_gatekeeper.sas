/*===========================================================================
  Study Lock-in - SAS gatekeeper entry point. Batch only:
    sas -sysin "<package>\sas\run_gatekeeper.sas" -sysparm "<path>\site.cfg"
  Keep site.cfg outside the package folder. Results go to output_dir in
  site.cfg. The package root is found from this program's own path.
 ===========================================================================*/
options nosource nonotes nosyntaxcheck;
%global LK_ROOT;
data _null_;
  length p $2048;
  p = getoption('sysin');
  i = findc(p, '/\', 'b');
  if i > 1 then p = substr(p, 1, i - 1);
  i = findc(p, '/\', 'b');
  if i > 1 then p = substr(p, 1, i - 1);
  call symputx('LK_ROOT', p, 'G');
run;
%include "&LK_ROOT/sas/lk_util.sas" "&LK_ROOT/sas/lk_sha256.sas" "&LK_ROOT/sas/lk_verify.sas" "&LK_ROOT/sas/gatekeeper.sas";
%lk_gk_begin(root=&LK_ROOT, site=%superq(SYSPARM));
%include &LK_INC1;
%lk_gk_config;
%include &LK_INC2;
%lk_gk_run;
%lk_gk_end;
