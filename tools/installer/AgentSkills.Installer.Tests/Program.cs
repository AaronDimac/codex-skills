using System.IO.Compression;
using System.Text;
using AgentSkills.Installer;
using System.Net;
using System.Text.Json.Nodes;
var count=0;
void Check(bool value,string message){count++;if(!value)throw new Exception(message);}
void Reject(Action action){count++;try{action();}catch(InvalidDataException){return;}throw new Exception("Unsafe input accepted.");}
byte[] Zip(params (string Name,string Text)[] files){using var memory=new MemoryStream();using(var zip=new ZipArchive(memory,ZipArchiveMode.Create,true))foreach(var file in files){using var writer=new StreamWriter(zip.CreateEntry(file.Name).Open());writer.Write(file.Text);}return memory.ToArray();}
var fixture=Path.Combine(Path.GetTempPath(),"wizard-core-"+Guid.NewGuid().ToString("N"));
var previousData=Environment.GetEnvironmentVariable("AGENT_SKILLS_INSTALLER_DATA_ROOT");
Environment.SetEnvironmentVariable("AGENT_SKILLS_INSTALLER_DATA_ROOT",Path.Combine(fixture,"data")+"/isolated");
try{
    var bytes=Encoding.UTF8.GetBytes("payload");var hash=BundleFiles.Hash(bytes);
    Check(BundleFiles.VerifyChecksum($"{hash}  sample.zip\n","sample.zip",bytes)==hash,"Valid checksum rejected.");
    Reject(()=>BundleFiles.VerifyChecksum($"{hash} sample.zip","sample.zip",[1,2]));
    Reject(()=>BundleFiles.VerifyChecksum($"{hash} sample.zip\n{hash} sample.zip","sample.zip",bytes));
    foreach(var name in new[]{"../escape","folder/../../escape","C:/absolute","file:stream","..\\escape"})Reject(()=>BundleFiles.Extract(Zip((name,"bad")),fixture));
    Reject(()=>BundleFiles.Extract(Zip(("same","one"),("SAME","two")),fixture));
    Check(!Directory.Exists(fixture),"Invalid archive wrote files.");
    BundleFiles.Extract(Zip(("nested/café with spaces.txt","test")),fixture);
    Check(File.ReadAllText(Path.Combine(fixture,"nested","café with spaces.txt"))=="test","Unicode extraction failed.");
    var pwsh=await Prerequisites.FindPowerShellAsync();Check(pwsh is not null,"PowerShell not found.");
    var run=await ProcessRunner.RunAsync(pwsh!,["-NoProfile","-Command","[Console]::Write('safe & argument'); exit 7"]);
    Check(run.ExitCode==7&&run.Output.Trim()=="safe & argument","Output or exit code lost.");
    var lines=new List<string>();run=await ProcessRunner.RunAsync(pwsh!,["-NoProfile","-Command","[Console]::WriteLine('out'); [Console]::Error.WriteLine('err')"],s=>{lock(lines)lines.Add(s);});
    Check(lines.Contains("out")&&lines.Contains("err")&&run.ExitCode==0,"Concurrent output lost.");
    run=await ProcessRunner.RunAsync(pwsh!,["-NoProfile","-Command","[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); [Console]::Write('café 日本語')"]);
    Check(run.Output.TrimEnd()=="café 日本語","UTF-8 process output was corrupted.");
    try{await ProcessRunner.RunAsync(pwsh!,["-NoProfile","-Command","Start-Sleep -Seconds 10"],timeoutSeconds:1);throw new Exception("Timeout ignored.");}catch(Exception ex)when(ex is OperationCanceledException or TimeoutException){count++;}
    var bundle=Zip((".agents/plugins/marketplace.json","{}"),("scripts/invoke-skill-installer.ps1","# fixture"),("tests/toolchain.json","{}"));
    var catalog=Encoding.UTF8.GetBytes(new JsonObject{["schemaVersion"]=1,["minimumInstallerVersion"]="0.1.0",["bundleSha256"]=BundleFiles.Hash(bundle)}.ToJsonString());
    var baseUrl="https://github.com/AaronDimac/codex-skills/releases/download/installer-v0.1.0/";
    var assets=new JsonArray(new[]{"skill-bundle.zip","catalog.json","checksums.sha256"}.Select(name=>(JsonNode)new JsonObject{["name"]=name,["browser_download_url"]=baseUrl+name}).ToArray());
    var releaseJson=new JsonArray(new JsonObject{["tag_name"]="plugin-v9",["draft"]=false,["prerelease"]=false},new JsonObject{["tag_name"]="installer-v0.1.0",["draft"]=false,["prerelease"]=false,["html_url"]="https://github.com/AaronDimac/codex-skills/releases/tag/installer-v0.1.0",["assets"]=assets});
    var responses=new Dictionary<string,byte[]>{[baseUrl+"skill-bundle.zip"]=bundle,[baseUrl+"catalog.json"]=catalog,[baseUrl+"checksums.sha256"]=Encoding.UTF8.GetBytes($"{BundleFiles.Hash(bundle)}  skill-bundle.zip\n{BundleFiles.Hash(catalog)}  catalog.json")};
    using var http=new HttpClient(new FixtureHttp(request=>request.RequestUri!.Host=="api.github.com"?Encoding.UTF8.GetBytes(releaseJson.ToJsonString()):responses[request.RequestUri.AbsoluteUri]));
    using var releases=new ReleaseService(http);
    var release=await releases.LatestAsync();Check(release.Tag=="installer-v0.1.0","Plugin release was selected as an installer release.");
    var downloaded=await releases.DownloadAsync(release);Check(File.Exists(Path.Combine(downloaded,"scripts","invoke-skill-installer.ps1")),"Verified bundle not downloaded.");
    Check(await releases.DownloadAsync(release)==downloaded,"Verified cache not reused.");
    File.WriteAllText(Path.Combine(downloaded,"scripts","invoke-skill-installer.ps1"),"customized");
    try{await releases.DownloadAsync(release);throw new Exception("Modified cache accepted.");}catch(IOException){count++;}
    responses[baseUrl+"skill-bundle.zip"]=[1,2,3];
    try{await releases.DownloadAsync(release);throw new Exception("Corrupt release accepted.");}catch(InvalidDataException){count++;}
    using var offline=new ReleaseService(new HttpClient(new FixtureHttp(_=>throw new HttpRequestException("Offline"))));
    try{await offline.LatestAsync();throw new Exception("Offline error ignored.");}catch(HttpRequestException){count++;}
    Console.WriteLine($"Installer core tests passed ({count} assertions).");
}finally{Environment.SetEnvironmentVariable("AGENT_SKILLS_INSTALLER_DATA_ROOT",previousData);var root=Path.GetFullPath(fixture);if(root.StartsWith(Path.GetFullPath(Path.GetTempPath()),StringComparison.OrdinalIgnoreCase)&&Directory.Exists(root))Directory.Delete(root,true);}

sealed class FixtureHttp(Func<HttpRequestMessage,byte[]> response):HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request,CancellationToken cancellationToken)=>Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK){Content=new ByteArrayContent(response(request))});
}
