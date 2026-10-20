#requires -Version 7.6
#requires -PSEdition Core
# Manual benchmark transport checks; deliberately excluded from run-regression.ps1.
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('cli-benchmark-check-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $fixture | Out-Null
try {
 $source=@'
using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
public class BenchmarkFixture {
 public static int Main(string[] args) {
  File.AppendAllText(Environment.GetEnvironmentVariable("BENCHMARK_PID_LOG"),Process.GetCurrentProcess().Id+"\n");
  string mode=Environment.GetEnvironmentVariable("BENCHMARK_MODE")??"";
  if(mode=="hang"){Thread.Sleep(10000);return 0;}
  if(mode=="flood")Console.Error.Write(new string('x',1100000));
  if(mode=="malformed"){Console.WriteLine("not json");return 0;}
  string envelope="{\"success\":true,\"command\":\"commands\",\"data\":{\"matches\":[]},\"errors\":[],\"warnings\":[]}";
  if(args[0]!="shell"){Console.WriteLine(envelope);return 0;}
  string line;
  while((line=Console.ReadLine())!=null){
   if(line.Contains("shutdown"))return 0;
   string id=Regex.Match(line,"\"id\":\"([^\"]+)\"").Groups[1].Value;
   if(mode=="wrongId")id="wrong";
   Console.WriteLine("{\"id\":\""+id+"\",\"exitCode\":0,\"envelope\":"+envelope+"}");
  }
  return 0;
 }
}
'@
 $exe=Join-Path $fixture 'unity.exe';New-FixtureExecutable -Source $source -OutputPath $exe
 $env:BENCHMARK_PID_LOG=Join-Path $fixture 'pids.txt'
 @'
import importlib.util, json, os, sys, threading, _thread, unittest
from pathlib import Path
sys.dont_write_bytecode=True
spec=importlib.util.spec_from_file_location('benchmark', sys.argv[1])
b=importlib.util.module_from_spec(spec); spec.loader.exec_module(b)
cli=sys.argv[2]; commands=[['commands','--format','json']]*3
check=unittest.TestCase()
for transport in ('launches','shell'):
    elapsed, result=b.sequence(cli,str(Path(cli).parent),commands,transport)
    assert elapsed>0 and len(result)==3
    cases=[('malformed', json.JSONDecodeError, 'Expecting value', 10),
           ('flood', ValueError, 'CLI output byte budget exhausted', 10),
           ('hang', TimeoutError, 'CLI sequence deadline exhausted', .5)]
    if transport=='shell':
        cases.append(('wrongId', ValueError, 'Unexpected shell response ID', 10))
    for mode, error, message, deadline in cases:
        b.ENV['BENCHMARK_MODE']=mode; b.DEADLINE=deadline
        with check.assertRaisesRegex(error, message, msg=f'{transport}: {mode}'):
            b.sequence(cli,str(Path(cli).parent),commands,transport)
    b.ENV['BENCHMARK_MODE']='hang'; b.DEADLINE=10
    timer=threading.Timer(.1,_thread.interrupt_main); timer.start()
    try:
        b.sequence(cli,str(Path(cli).parent),commands,transport)
        raise AssertionError('Interruption ignored')
    except KeyboardInterrupt: pass
    finally: timer.cancel()
    b.ENV['BENCHMARK_MODE']=''; b.DEADLINE=10
print('Benchmark success, malformed output, byte limit, timeout, correlation and interruption checks passed.')
'@ | python - (Join-Path $PSScriptRoot 'unity-cli-benchmark.py') $exe
 if($LASTEXITCODE -ne 0){throw 'Benchmark checks failed'}
 foreach($processId in Get-Content $env:BENCHMARK_PID_LOG){
  if(Get-Process -Id ([int]$processId) -ErrorAction SilentlyContinue){throw "Benchmark leaked process $processId"}
 }
} finally {
 Remove-Item Env:BENCHMARK_PID_LOG -ErrorAction SilentlyContinue
 $full=[IO.Path]::GetFullPath($fixture);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+'\'
 if($full.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $full -Recurse -Force}
}
