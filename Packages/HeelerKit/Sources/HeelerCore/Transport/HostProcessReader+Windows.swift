import Foundation

/// The same few facts on a native Windows Host (ADR 0034), as one bounded exec of
/// PowerShell, which prints the lines the POSIX script prints.
///
/// Windows has no `/proc`. The tree comes from CIM, a process's start is its
/// creation FILETIME as decimal digits, the value the Heeler extension's label
/// reads the same way (`StartTime.ToFileTimeUtc()`), its variables and argv
/// come from its own memory, and its open files from its handles. As on POSIX the
/// script filters on the Host: no other variable or argument leaves it.
///
/// `HOME` reads from `USERPROFILE`, the home these programs use on Windows. A
/// process another account owns reads as unavailable.
package extension HostProcessReader {
    static func windowsScript(_ request: Request, nonce: String) throws -> String {
        for pid in request.pids where !isProcessID(pid) { throw Refusal.pid(pid) }
        guard request.pids.count <= processCap else { throw Refusal.tooManyProcesses(request.pids.count) }
        if let root = request.descendantsOf, !request.pids.contains(root) { throw Refusal.descendantRoot(root) }
        // The script prints a name in upper case, whatever case the block holds.
        for name in request.valuesOf + request.namesOf + request.namesWithPrefix
        where !isVariableName(name) || name != name.uppercased() {
            throw Refusal.variableName(name)
        }
        for argument in request.argumentsAmong where !isArgumentWord(argument) {
            throw Refusal.argument(argument)
        }

        func list(_ names: [String]) -> String {
            "@(\(names.map { "'\($0)'" }.joined(separator: ",")))"
        }
        let wanted = request.valuesOf.map { $0 == windowsHomeAlias ? windowsHomeVariable : $0 }
        return [
            HerdrCoreLocator.windowsPrelude,
            "$ErrorActionPreference='Stop'",
            // The block's offsets below hold for a 64-bit reader only.
            "if([IntPtr]::Size -ne 8){exit 1}",
            windowsHelpers(request),
            "$ids=@(\(request.pids.joined(separator: ",")))",
            "$root=\(request.descendantsOf ?? "0")",
            "$want=\(list(wanted))",
            "$names=\(list(request.namesOf))",
            "$pre='\(prefixPattern(request.namesWithPrefix))'",
            request.readsArguments
                ? "$words=[Collections.Generic.HashSet[string]]::new([string[]]\(list(request.argumentsAmong)))" : "",
            windowsFunctions(request),
            "say ''",
            "say '\(beginMarker(nonce))'",
            "foreach($p in $ids){readOne $p}",
            request.descendantsOf == nil ? "" : windowsWalk,
            "say ''",
            "say '\(endMarker(nonce))'",
            "exit 0",
        ].joined(separator: "\n")
    }

    /// One read on a native Windows Host through `run`, which runs the script
    /// as one bounded exec: a core's, or a Rex or Herdr TUI Host's, whose Chat reads
    /// processes the same way (ADR 0056). A script the read refuses to build throws
    /// before anything runs; an exec that fails, or output cut short or
    /// garbled, answers nothing, so Chat says it cannot tell.
    static func readWindows(
        _ request: Request, nonce: String = makeNonce(), run: @Sendable (String) async throws -> GitExecResult
    ) async throws -> [String: Facts] {
        let script = try windowsScript(request, nonce: nonce)
        let result = try await run(script)
        guard result.exitStatus == 0 else { return [:] }
        return (try? parseWindows(stdout: result.stdout, nonce: nonce, request: request)) ?? [:]
    }

    /// As ``parse(stdout:nonce:request:)``, with each fact in the form the binder's
    /// rules already read: an image's name without `.exe` or case, and an absolute
    /// path as the form SFTP opens and `RemoteFilePath` takes.
    static func parseWindows(stdout: Data, nonce: String, request: Request) throws -> [String: Facts] {
        try parse(stdout: stdout, nonce: nonce, request: request).mapValues { facts in
            var facts = facts
            facts.name = facts.name.map(windowsProgramName)
            facts.variables = facts.variables.mapValues { variable in
                guard case .value(let value) = variable else { return variable }
                return .value(RemoteFilePath.windowsForSFTP(value))
            }
            if case .value(let paths) = facts.openFiles {
                facts.openFiles = .value(
                    paths.map { path in
                        RemoteFilePath.windowsForSFTP(
                            path.hasPrefix(windowsVerbatimPrefix)
                                ? String(path.dropFirst(windowsVerbatimPrefix.count)) : path)
                    })
            }
            return facts
        }
    }

    /// A whole name in upper case that starts with one of these, empty for none.
    /// Each is a checked variable name, so none of them is regex syntax, and a name
    /// that could not stand as one word on a line is not printed at all.
    private static func prefixPattern(_ prefixes: [String]) -> String {
        prefixes.isEmpty ? "" : "^(?:\(prefixes.joined(separator: "|")))[A-Z0-9_]*$"
    }

    private static let windowsHomeAlias = "HOME"
    private static let windowsHomeVariable = "USERPROFILE"
    private static let windowsVerbatimPrefix = "\\\\?\\"

    /// An image's name as a Windows read gives it: lower case, without `.exe`.
    static func windowsProgramName(_ image: String) -> String {
        let name = image.lowercased()
        return name.hasSuffix(".exe") ? String(name.dropLast(".exe".count)) : name
    }

    /// C# 5, which Windows PowerShell 5.1 compiles. `Env` is the raw block, read after
    /// the size and pointer in `RTL_USER_PROCESS_PARAMETERS`, for the caller to filter.
    /// A failed read leaves zeros, which its size check turns away, and the process
    /// ends at once, so its handles need no closing.
    private static func windowsHelpers(_ request: Request) -> String {
        let members =
            [windowsMemoryMembers] + (request.readsArguments ? [windowsArgumentMembers] : [])
            + (request.readsOpenFiles ? [windowsOpenFileMembers] : [])
        return """
            Add-Type -TypeDefinition @'
            using System;using System.Collections.Generic;using System.Runtime.InteropServices;using System.Text;using System.Threading;
            public static class HeelerProc{
            \(members.joined(separator: "\n"))
            }
            '@
            """
    }

    private static let windowsMemoryMembers = """
        [DllImport("kernel32")]static extern IntPtr OpenProcess(int a,bool i,int p);
        [DllImport("kernel32")]static extern bool ReadProcessMemory(IntPtr h,IntPtr a,byte[] b,IntPtr n,out IntPtr r);
        [DllImport("ntdll")]static extern int NtQueryInformationProcess(IntPtr h,int c,IntPtr[] b,int n,out int r);
        static long Q(IntPtr h,long a){byte[] b=new byte[8];IntPtr r;ReadProcessMemory(h,(IntPtr)a,b,(IntPtr)8,out r);return BitConverter.ToInt64(b,0);}
        static long P(int p,out IntPtr h){h=OpenProcess(0x410,false,p);IntPtr[] i=new IntPtr[6];int r;return h==IntPtr.Zero||NtQueryInformationProcess(h,0,i,48,out r)!=0?0:Q(h,i[1].ToInt64()+0x20);}
        static string U(IntPtr h,long a,long n){if(n<=0||n>1048576)return null;byte[] b=new byte[n];IntPtr r;return ReadProcessMemory(h,(IntPtr)a,b,(IntPtr)n,out r)?Encoding.Unicode.GetString(b):null;}
        public static string Env(int p){IntPtr h;long q=P(p,out h);return q==0?null:U(h,Q(h,q+0x80),Q(h,q+0x3F0));}
        """

    private static let windowsArgumentMembers = """
        [DllImport("shell32",CharSet=CharSet.Unicode)]static extern IntPtr CommandLineToArgvW(string s,out int n);
        public static string[] Args(int p){IntPtr h;long q=P(p,out h);string s=q==0?null:U(h,Q(h,q+0x78),Q(h,q+0x70)&0xFFFF);if(s==null)return null;int n;IntPtr v=CommandLineToArgvW(s,out n);if(v==IntPtr.Zero)return null;var o=new string[n];for(int i=0;i<n;i++)o[i]=Marshal.PtrToStringUni(Marshal.ReadIntPtr(v,i*8));return o;}
        """

    private static let windowsOpenFileMembers = """
        [DllImport("kernel32")]static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32")]static extern bool DuplicateHandle(IntPtr s,IntPtr h,IntPtr t,out IntPtr o,int a,bool i,int f);
        [DllImport("kernel32")]static extern int GetFileType(IntPtr h);
        [DllImport("kernel32",CharSet=CharSet.Unicode)]static extern int GetFinalPathNameByHandle(IntPtr h,StringBuilder b,int n,int f);
        [DllImport("ntdll")]static extern int NtQueryInformationProcess(IntPtr h,int c,IntPtr b,int n,out int r);
        static IntPtr me=(IntPtr)(-1);static long kind=-1;static int stuck;
        static long[][] Handles(IntPtr p){int n=1<<20,r;IntPtr b=Marshal.AllocHGlobal(n);if(NtQueryInformationProcess(p,51,b,n,out r)!=0)return null;var o=new long[Marshal.ReadInt64(b)][];for(int i=0;i<o.Length;i++){int k=16+i*40;o[i]=new long[]{Marshal.ReadInt64(b,k),Marshal.ReadInt32(b,k+28)};}Marshal.FreeHGlobal(b);return o;}
        public static string[] Files(int pid){
        if(kind<0)using(var f=System.IO.File.OpenRead(System.IO.Path.Combine(Environment.SystemDirectory,"ntdll.dll"))){long v=f.SafeFileHandle.DangerousGetHandle().ToInt64();foreach(var e in Handles(me)??new long[0][])if(e[0]==v)kind=e[1];}
        IntPtr p=OpenProcess(0x440,false,pid);var all=kind<0||p==IntPtr.Zero?null:Handles(p);if(all==null)return null;
        var l=Array.FindAll(all,e=>e[1]==kind);var o=new HashSet<string>();int at=0;
        while(at<l.Length){int cur=at;bool done=false;var w=new Thread(()=>{var q=new StringBuilder(4096);for(;cur<l.Length;cur++){IntPtr d;if(!DuplicateHandle(p,(IntPtr)l[cur][0],me,out d,0,false,2))continue;int c=GetFileType(d)==1?GetFinalPathNameByHandle(d,q,4096,0):0;if(c>0&&c<4096)lock(o)o.Add(q.ToString());CloseHandle(d);}done=true;});w.IsBackground=true;w.Start();
        int seen=-1,idle=0;while(!w.Join(150)){if(cur!=seen){seen=cur;idle=0;}else if(++idle>3)break;}
        if(done)break;if(++stuck>8)return null;at=cur+1;}
        lock(o){if(o.Count>\(openFileCap))return null;var a=new string[o.Count];o.CopyTo(a);return a;}}
        """

    /// A process's start is 0 when it cannot be read, so it prints `-`.
    private static func windowsFunctions(_ request: Request) -> String {
        [
            windowsProcessStart,
            request.readsOpenFiles ? windowsOpenFiles : "",
            request.readsArguments ? windowsArguments(ordered: request.preservesArgumentOrder) : "",
            "}",
        ].joined(separator: "\n")
    }

    private static let windowsProcessStart = """
        function hexOf($v){[BitConverter]::ToString([Text.Encoding]::UTF8.GetBytes($v)).Replace('-','').ToLowerInvariant()}
        function startOf($p){try{[Diagnostics.Process]::GetProcessById($p).StartTime.ToFileTimeUtc()}catch{0}}
        function readOne($p){
        $t=startOf $p;say "S $p $(if($t){$t}else{'-'})"
        if($want.Count+$names.Count+$pre.Length){
        $b=[HeelerProc]::Env($p)
        if($b){
        foreach($e in $b.Split([char]0)){
        if(!$e){break}
        $at=$e.IndexOf('=',1);if($at -lt 1){continue}
        $n=$e.Substring(0,$at);$v=$e.Substring($at+1)
        if($want -contains $n){say "V $p $($n.ToUpper()-replace'^\(windowsHomeVariable)$','\(windowsHomeAlias)') $(if($v){hexOf $v}else{'-'})"}
        if($v -and ($names -contains $n -or ($pre -and $n.ToUpper()-cmatch$pre))){say "N $p $($n.ToUpper())"}
        }
        say "E $p ok"
        }else{say "E $p -"}
        }
        """

    private static let windowsOpenFiles = """
        $f=[HeelerProc]::Files($p)
        if($null -ne $f){foreach($x in $f){say "F $p $(hexOf $x)"};say "O $p ok"}else{say "O $p -"}
        """

    private static func windowsArguments(ordered: Bool) -> String {
        """
        $a=[HeelerProc]::Args($p)
        if($null -ne $a){
        foreach($x in $a){if($words.Contains($x)){say "A $p $(hexOf $x)"}}
        \(ordered ? windowsArgumentOrder : "")
        say "B $p ok"
        }else{say "B $p -"}
        """
    }

    private static let windowsArgumentOrder = """
        foreach($x in $a){
        $c=$x.IndexOf('=');$dash=$x.StartsWith('-',[StringComparison]::Ordinal)
        $y=if($words.Contains($x)){$x}elseif($c -gt 0 -and $dash -and $words.Contains($x.Substring(0,$c))){$x.Substring(0,$c+1)}elseif($dash){'-'}
        say "R $p $(if($y){hexOf $y}else{'-'})"
        }
        """

    /// A child older than its parent is under a pid that was reused, so it is not one.
    /// Past the cap only the root's own line prints, as on POSIX.
    private static let windowsWalk = """
        function imageOf($c){if($c.Name -cmatch '^[A-Za-z0-9._-]+$'){$c.Name}else{'-'}}
        if($root){
        $all=@{};$kids=@{}
        foreach($c in gcim Win32_Process -Property ProcessId,ParentProcessId,Name){
        $me=[int]$c.ProcessId;$all[$me]=$c;$kids[[int]$c.ParentProcessId]+=,$me
        }
        $walk=@($root);$met=@{$root=1};$h=0
        while($h -lt $walk.Count){
        $o=$walk[$h];$h++
        foreach($y in $kids[$o]){
        if($met[$y] -or (startOf $y) -lt (startOf $o)){continue}
        $met[$y]=1;$walk+=$y
        }
        }
        if($all[$root]){say "T $root $($all[$root].ParentProcessId) $(imageOf $all[$root])"}
        if($walk.Count-1 -gt \(processCap)){say "W $root -"}else{
        $tail=$walk|select -Skip 1
        foreach($y in $tail){say "T $y $($all[$y].ParentProcessId) $(imageOf $all[$y])"}
        say "W $root ok"
        foreach($y in $tail){readOne $y}
        }
        }
        """
}
