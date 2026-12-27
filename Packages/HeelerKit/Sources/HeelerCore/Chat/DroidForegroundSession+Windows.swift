import Foundation

package extension DroidForegroundSession {
    static func readWindows(
        pid: String, start: String, home: String, run: @Sendable (String) async throws -> GitExecResult
    ) async throws -> DroidForegroundSession? {
        guard let script = windowsScript(pid: pid, start: start, home: home) else { return nil }
        let result = try await run(script)
        guard result.exitStatus == 0, result.stdout.count <= 8192,
              let read = try? JSONDecoder().decode(Self.self, from: result.stdout) else { return nil }
        return Self(
            session: read.session, file: RemoteFilePath.windowsForSFTP(read.file),
            controller: read.controller, controllerStart: read.controllerStart)
    }

    internal static func windowsScript(pid: String, start: String, home: String) -> String? {
        guard let pid = Int32(pid), pid > 0, let start = Int64(start), start > 0,
              let home = WindowsStagePath.windowsPath(fromSFTP: home) else { return nil }
        return #"""
            \#(HerdrCoreLocator.windowsPrelude)
            $ErrorActionPreference='Stop'
            $droid=\#(pid);$born=\#(start);$root=\#(PowerShellCommand.literal(home))+'\.factory'
            $closed=@{};$others=@{};$run=''
            function alive{[Diagnostics.Process]::GetProcessById($droid).StartTime.ToFileTimeUtc() -eq $born}
            function open($path){[IO.File]::Open($path,'Open','Read','ReadWrite,Delete')}
            function record($id){
            if($id -cnotmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'){return}
            foreach($d in [IO.Directory]::GetDirectories("$root\sessions")){
            if(![IO.File]::Exists("$d\$id.jsonl")){continue}
            $s=open "$d\$id.jsonl"
            $b=[byte[]]::new(64KB);$n=$s.Read($b,0,$b.Length);$s.Close()
            $r=[Text.Encoding]::UTF8.GetString($b,0,$n).Split([char]10)[0]|ConvertFrom-Json
            if($r.type -ceq 'session_start' -and $r.id -ceq $id){@{file="$d\$id.jsonl";child=!!$r.callingSessionId}}
            return
            }
            }
            function newer($id){
            try{
            $o=[IO.FileInfo]"$root\state\forwarded-session-origins.json"
            if(!$o.Exists -or ([DateTime]::UtcNow-$o.LastWriteTimeUtc).TotalSeconds -ge 25){return $false}
            $last=([IO.File]::ReadAllText($o.FullName)|ConvertFrom-Json).origins[-1].sessionId
            return $last -and $last -cne $id -and !$others[$last] -and !(record $last).child
            }catch{return $false}
            }
            function handedOver{
            foreach($c in ([wmisearcher]"SELECT ProcessId,CommandLine FROM Win32_Process WHERE ParentProcessId=$droid AND Name='droid.exe'").Get()){
            if($c.CommandLine -notmatch ' exec --input-format stream-jsonrpc --output-format stream-jsonrpc\s*$'){continue}
            $own=@($others.Keys|?{$others[$_] -eq $c.ProcessId})
            if(!$own -or @($own|?{!(record $_).child})){return $true}
            }
            return $false
            }
            function check($line){
            if($line -cnotmatch '^\[([^\]]+)\] INFO: \[(SessionController\] Session (?:created|loaded)|Daemon\] Session closed) \|[^{]*(\{.*)'){return}
            $when=$Matches[1];$ends=$Matches[2] -ceq 'Daemon] Session closed';$info=$Matches[3]|ConvertFrom-Json
            $id=$info.sessionId
            if($info.'process.pid' -ne $droid){if(!$ends -and !$others[$id]){$others[$id]=$info.'process.pid'};return}
            $instance=$info.'factory.process.instance_id'
            if([DateTimeOffset]::Parse($when,[Globalization.CultureInfo]::InvariantCulture).ToFileTime() -lt $born){exit 0}
            if(!$instance -or ($run -and $instance -cne $run)){exit 0}
            $script:run=$instance
            if($ends){$closed[$id]=1;return}
            $found=record $id
            if(!$found){exit 0}
            if($found.child){return}
            if($closed[$id] -or (newer $id) -or (handedOver) -or !(alive)){exit 0}
            say (@{session=$id;file=$found.file;controller="$droid";controllerStart="$born"}|ConvertTo-Json -Compress)
            exit 0
            }
            if(!(alive)){exit 0}
            $left=128MB
            foreach($log in @("$root\logs\droid-log-single.log")+@([IO.Directory]::GetFiles("$root\logs",'droid-log-single.log.????-??-??')|sort -Descending|select -First 2)){
            $f=open $log
            for($try=1;($at=$f.Length);$try++){
            $f.Position=$at-1
            if($f.ReadByte() -eq 10){break}
            if($try -eq 3){exit 0}
            sleep -Milliseconds 30
            }
            $rest=''
            while($at -and $left){
            $n=[int][Math]::Min([Math]::Min(256KB,$at),$left);$at-=$n;$left-=$n;$f.Position=$at
            $b=[byte[]]::new($n);$got=0
            while($got -lt $n){$r=$f.Read($b,$got,$n-$got);if(!$r){exit 0};$got+=$r}
            $t=[Text.Encoding]::GetEncoding(28591).GetString($b)+$rest
            $first=if($at){$t.IndexOf([char]10)}else{-1}
            $end=$t.Length
            while($end -gt 0 -and ($hit=$t.LastIndexOf('] Session ',$end-1,[StringComparison]::Ordinal)) -gt $first){
            $begin=$t.LastIndexOf([char]10,$hit)+1;$stop=$t.IndexOf([char]10,$hit)
            if($stop -lt 0){$stop=$t.Length}
            check $t.Substring($begin,$stop-$begin)
            $end=$begin
            }
            $rest=if($first -lt 0){$t}else{$t.Substring(0,$first)}
            }
            $f.Close()
            }
            exit 0
            """#
    }
}
