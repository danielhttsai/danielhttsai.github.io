/*===========================================================================
  Study Lock-in - SAS library: SHA-256 of files
  SAS 9.4M6 and later, and SAS Viya: HASHING_FILE('SHA256', path, 0), which
  hashes the file's bytes exactly (option 0 = the argument is a path).
  Earlier releases, or site.cfg sas.hash = datastep: FIPS 180-4 SHA-256
  written as a DATA step (bytes read with RECFM=F LRECL=1, 32-bit words
  held exactly in doubles, rotations by integer arithmetic, BXOR/BAND).
  Both give the same digest as sha256sum, Web Crypto and R.
 ===========================================================================*/

%global LK_HASHFN;

%macro lk_hash_method(force=);
  %if %upcase(&force) = DATASTEP %then %let LK_HASHFN = DATASTEP;
  %else %if %substr(&sysvlong, 1, 1) = V %then %let LK_HASHFN = HASHING_FILE;
  %else %if %substr(&sysvlong, 1, 4) = 9.04 and %substr(&sysvlong, 9, 1) >= 6 %then %let LK_HASHFN = HASHING_FILE;
  %else %let LK_HASHFN = DATASTEP;
  %if %sysfunc(exist(work._lkf)) = 0 %then %do;
    proc fcmp outlib=work._lkf.sha;
      function lk_rotr(x, n);
        return (brshift(x, n) + mod(x, 2**n) * 2**(32 - n));
      endsub;
    run;
  %end;
  options cmplib=work._lkf;
%mend lk_hash_method;

/* hash of one file -> macro variable &mvar (lower-case hex) */
%macro lk_sha256(path, mvar);
  %global &mvar;
  %let &mvar = ;
  %let _lk_hpath = %superq(path);
  %if %sysfunc(fileexist(%superq(path))) = 0 %then %return;
  %if &LK_HASHFN = HASHING_FILE %then %do;
    data _null_;
      length p $2048 h $64;
      p = symget('_lk_hpath');
      h = lowcase(hashing_file('SHA256', p, 0));
      call symputx("&mvar", h, 'G');
    run;
  %end;
  %else %do;
    data _null_;
      length p $2048 hx $64;
      p = symget('_lk_hpath');
      array K[0:63] _temporary_ (
        1116352408 1899447441 3049323471 3921009573 961987163 1508970993 2453635748 2870763221
        3624381080 310598401 607225278 1426881987 1925078388 2162078206 2614888103 3248222580
        3835390401 4022224774 264347078 604807628 770255983 1249150122 1555081692 1996064986
        2554220882 2821834349 2952996808 3210313671 3336571891 3584528711 113926993 338241895
        666307205 773529912 1294757372 1396182291 1695183700 1986661051 2177026350 2456956037
        2730485921 2820302411 3259730800 3345764771 3516065817 3600352804 4094571909 275423344
        430227734 506948616 659060556 883997877 958139571 1322822218 1537002063 1747873779
        1955562222 2024104815 2227730452 2361852424 2428436474 2756734187 3204031479 3329325298);
      array H[0:7] _temporary_;
      array W[0:63] _temporary_;
      array B[0:63] _temporary_;
      M = 4294967296;
      H[0] = 1779033703; H[1] = 3144134277; H[2] = 1013904242; H[3] = 2773480762;
      H[4] = 1359893119; H[5] = 2600822924; H[6] = 528734635;  H[7] = 1541459225;
      nbytes = 0; bi = 0;
      infile dummy filevar=p recfm=f lrecl=1 end=eof;
      do while (not eof);
        input byte pib1.;
        B[bi] = byte; bi + 1; nbytes + 1;
        if bi = 64 then do; link block; bi = 0; end;
      end;
      /* padding: 0x80, zeros, 64-bit big-endian bit length */
      B[bi] = 128; bi + 1;
      if bi > 56 then do;
        do while (bi < 64); B[bi] = 0; bi + 1; end;
        link block; bi = 0;
      end;
      do while (bi < 56); B[bi] = 0; bi + 1; end;
      bits = nbytes * 8;
      do j = 7 to 0 by -1; B[56 + j] = mod(bits, 256); bits = floor(bits / 256); end;
      link block;
      hx = '';
      do j = 0 to 7; hx = cats(hx, put(H[j], hex8.)); end;
      call symputx("&mvar", lowcase(hx), 'G');
      stop;
    block:
      do t = 0 to 15;
        W[t] = ((B[4*t] * 256 + B[4*t + 1]) * 256 + B[4*t + 2]) * 256 + B[4*t + 3];
      end;
      do t = 16 to 63;
        x = W[t - 15]; s0 = bxor(bxor(lk_rotr(x, 7), lk_rotr(x, 18)), brshift(x, 3));
        x = W[t - 2];  s1 = bxor(bxor(lk_rotr(x, 17), lk_rotr(x, 19)), brshift(x, 10));
        W[t] = mod(W[t - 16] + s0 + W[t - 7] + s1, M);
      end;
      a = H[0]; b2 = H[1]; c = H[2]; d = H[3]; e = H[4]; f = H[5]; g = H[6]; hh = H[7];
      do t = 0 to 63;
        S1 = bxor(bxor(lk_rotr(e, 6), lk_rotr(e, 11)), lk_rotr(e, 25));
        ch = bxor(band(e, f), band(M - 1 - e, g));
        t1 = mod(hh + S1 + ch + K[t] + W[t], M);
        S0 = bxor(bxor(lk_rotr(a, 2), lk_rotr(a, 13)), lk_rotr(a, 22));
        mj = bxor(bxor(band(a, b2), band(a, c)), band(b2, c));
        t2 = mod(S0 + mj, M);
        hh = g; g = f; f = e; e = mod(d + t1, M); d = c; c = b2; b2 = a; a = mod(t1 + t2, M);
      end;
      H[0] = mod(H[0] + a, M);  H[1] = mod(H[1] + b2, M); H[2] = mod(H[2] + c, M);  H[3] = mod(H[3] + d, M);
      H[4] = mod(H[4] + e, M);  H[5] = mod(H[5] + f, M);  H[6] = mod(H[6] + g, M);  H[7] = mod(H[7] + hh, M);
      return;
    run;
  %end;
%mend lk_sha256;
