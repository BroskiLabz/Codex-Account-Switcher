import fcntl, json, pathlib, subprocess, sys, tempfile, time
native=pathlib.Path(sys.argv[1])
with tempfile.TemporaryDirectory(prefix="switcher-native-lock-") as root:
 home=pathlib.Path(root)/"codex"; home.mkdir()
 (home/"config.toml").write_text('cli_auth_credentials_store = "file"\n')
 env={"PATH":"/usr/bin:/bin","HOME":root,"CODEX_HOME":str(home),"TMPDIR":root}
 with (home/"auth.json.lock").open("a+b") as lock:
  fcntl.flock(lock,fcntl.LOCK_EX)
  proc=subprocess.Popen([str(native),"login","--with-api-key"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env=env)
  try:
   proc.stdin.write(b"test-only-native-lock-probe\n");proc.stdin.close();proc.stdin=None
   time.sleep(.4)
   blocked=proc.poll() is None and not (home/"auth.json").exists()
   print("native_waited_for_auth_json_lock="+str(blocked));assert blocked
   fcntl.flock(lock,fcntl.LOCK_UN)
   proc.communicate(timeout=8)
   print("native_exit="+str(proc.returncode))
   committed=(home/"auth.json").exists()
   print("native_file_commit_after_unlock="+str(committed))
   assert proc.returncode==0 and json.loads((home/"auth.json").read_text())["OPENAI_API_KEY"]=="test-only-native-lock-probe"
  finally:
   if proc.poll() is None: proc.kill();proc.wait()
