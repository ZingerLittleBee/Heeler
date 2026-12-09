import Foundation

/// Reads a few facts about processes on a Host without leaking their
/// environment: when each started, named environment variables, and the files
/// it holds open. Pure: it builds one bounded script, which a caller runs in
/// one exec, and parses what the script prints (ADR 0034).
///
/// Only pids, variable names and the nonce reach the script, each validated,
/// so nothing from a Terminal becomes a shell word, and it takes no file path.
/// The script filters on the Host: no other variable's name or value leaves it.
package enum HostProcessReader {
    package struct Request: Equatable, Sendable {
        /// Decimal process ids. Anything else is refused before a script exists.
        package var pids: [String]
        package var readsStart = false
        /// Exact names whose values are read.
        package var valuesOf: [String] = []
        /// Names reported only when non-empty, never with a value or `=`.
        package var namesOf: [String] = []
        /// As ``namesOf``, for any name starting with one of these.
        package var namesWithPrefix: [String] = []
        package var readsOpenFiles = false
        /// Exact arguments reported when a process's argv holds them. Nothing else in
        /// an argv leaves the Host, since an argv can hold a secret, past one exception:
        /// macOS's walk reports argv[0]'s last path part as a process's ``Facts/name``.
        package var argumentsAmong: [String] = []
        /// Also keeps argument order and empty placeholders for redacted words.
        /// An asked option followed by `=` keeps its name, never its value
        /// unless the whole argument is in `argumentsAmong`.
        package var preservesArgumentOrder = false
        /// One of ``pids``: also finds its descendants on the Host and reads
        /// each of them the same way, since nothing can name them beforehand.
        package var descendantsOf: String?
        /// A macOS Rex Devin validates its direct ACP writer between paste and Enter.
        /// Walk from the foreground PID without asking ps to list unrelated processes.
        package var prefersDarwinChildPIDs = false

        package var readsEnvironment: Bool {
            !valuesOf.isEmpty || !namesOf.isEmpty || !namesWithPrefix.isEmpty
        }

        package var readsArguments: Bool { !argumentsAmong.isEmpty }

        package init(
            pids: [String],
            readsStart: Bool = false,
            valuesOf: [String] = [],
            namesOf: [String] = [],
            namesWithPrefix: [String] = [],
            readsOpenFiles: Bool = false,
            argumentsAmong: [String] = [],
            preservesArgumentOrder: Bool = false,
            descendantsOf: String? = nil,
            prefersDarwinChildPIDs: Bool = false
        ) {
            self.pids = pids
            self.readsStart = readsStart
            self.valuesOf = valuesOf
            self.namesOf = namesOf
            self.namesWithPrefix = namesWithPrefix
            self.readsOpenFiles = readsOpenFiles
            self.argumentsAmong = argumentsAmong
            self.preservesArgumentOrder = preservesArgumentOrder
            self.descendantsOf = descendantsOf
            self.prefersDarwinChildPIDs = prefersDarwinChildPIDs
        }
    }

    /// Which reads the script carries. Production asks the Host's kernel, in
    /// the same exec; a test names one, and points Linux at a fake proc tree.
    package enum Platform: Equatable, Sendable {
        case hostKernel
        case linux(procRoot: String)
        case macOS
    }

    package enum Refusal: Error, Equatable {
        case pid(String)
        case tooManyProcesses(Int)
        case variableName(String)
        case procRoot(String)
        case descendantRoot(String)
        case argument(String)
    }

    /// The output was cut short or does not read as this script's.
    package struct MalformedOutput: Error, Equatable {}

    package enum Reading<Value: Equatable & Sendable>: Equatable, Sendable {
        case value(Value)
        /// Gone, not dumpable, another user's, or not asked for.
        case unavailable
    }

    package enum Variable: Equatable, Sendable {
        case value(String)
        /// The environment was read and does not hold this name.
        case unset
        case unavailable
    }

    package struct Facts: Equatable, Sendable {
        package var start: Reading<String> = .unavailable
        /// Every name in ``Request/valuesOf``.
        package var variables: [String: Variable] = [:]
        package var nonEmptyNames: Reading<Set<String>> = .unavailable
        package var openFiles: Reading<[String]> = .unavailable
        /// Those of ``Request/argumentsAmong`` the argv holds.
        package var arguments: Reading<Set<String>> = .unavailable
        package var argumentVector: Reading<[String]> = .unavailable
        /// In ``Request/descendantsOf``'s walk: the parent, and the process's name,
        /// `-` when it holds anything but `[A-Za-z0-9._-]`. Linux gives the kernel's name,
        /// macOS the last path part of argv[0] (so a title), Windows the image's name.
        package var parent: String?
        package var name: String?
        /// On the walk's root: everything under it, each with its own facts.
        /// Unavailable on a platform with no recorded method, past the cap, where
        /// part of a tree could hide the process a caller looks for, or when nothing
        /// could be listed. So a process it leaves out is not there.
        package var descendants: Reading<[String]> = .unavailable

        package init(start: Reading<String> = .unavailable, variables: [String: Variable] = [:], nonEmptyNames: Reading<Set<String>> = .unavailable, openFiles: Reading<[String]> = .unavailable, arguments: Reading<Set<String>> = .unavailable, argumentVector: Reading<[String]> = .unavailable, parent: String? = nil, name: String? = nil, descendants: Reading<[String]> = .unavailable) {
            self.start = start
            self.variables = variables
            self.nonEmptyNames = nonEmptyNames
            self.openFiles = openFiles
            self.arguments = arguments
            self.argumentVector = argumentVector
            self.parent = parent
            self.name = name
            self.descendants = descendants
        }
    }

    /// The script's output past this is cut, with its end marker, so the read
    /// fails rather than answering in part. The exec's watchdog bounds its time.
    private static let outputCap = 2_097_152
    package static let processCap = 64
    /// More open descriptors than this read as unavailable.
    private static let openFileCap = 1024

    package static func makeNonce() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<12).map { _ in
            String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator))
        }.joined()
    }

    // MARK: Script

    package static func script(
        _ request: Request, nonce: String, platform: Platform = .hostKernel
    ) throws -> Data {
        for pid in request.pids where !isProcessID(pid) {
            throw Refusal.pid(pid)
        }
        guard request.pids.count <= processCap else {
            throw Refusal.tooManyProcesses(request.pids.count)
        }
        if let root = request.descendantsOf, !request.pids.contains(root) {
            throw Refusal.descendantRoot(root)
        }
        for name in request.valuesOf + request.namesOf + request.namesWithPrefix
        where !isVariableName(name) {
            throw Refusal.variableName(name)
        }
        for argument in request.argumentsAmong where !isArgumentWord(argument) {
            throw Refusal.argument(argument)
        }
        var lines = [
            "LC_ALL=C",
            "export LC_ALL",
            "exec 2>/dev/null",
            "set -f",
        ]
        let singleOpenFilesFastPath =
            request.pids.count == 1
            && request.descendantsOf == nil
            && !request.readsEnvironment
            && !request.readsArguments
            && request.readsStart
            && request.readsOpenFiles
        switch platform {
        case .linux(let root):
            guard isProcRoot(root) else { throw Refusal.procRoot(root) }
            lines += linuxReads(request, root: root, singleOpenFilesFastPath: singleOpenFilesFastPath)
        case .macOS:
            lines += macOSReads(request, singleOpenFilesFastPath: singleOpenFilesFastPath)
        case .hostKernel:
            lines.append("case $(uname -s) in")
            lines.append("Linux)")
            lines += linuxReads(request, root: "/proc", singleOpenFilesFastPath: singleOpenFilesFastPath)
            lines.append(";;")
            lines.append("Darwin)")
            lines += macOSReads(request, singleOpenFilesFastPath: singleOpenFilesFastPath)
            lines.append(";;")
            lines.append("*)")
            lines += unavailableReads(request)
            lines.append(";;")
            lines.append("esac")
        }
        lines.append("{")
        lines.append("printf '%s\\n' '\(beginMarker(nonce))'")
        lines.append("run_all")
        lines.append("printf '\\n%s\\n' '\(endMarker(nonce))'")
        lines.append("} | head -c \(outputCap)")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private static func linuxReads(
        _ request: Request, root: String, singleOpenFilesFastPath: Bool
    ) -> [String] {
        let pidArgs = request.pids.joined(separator: " ")
        let walkRoot = request.descendantsOf ?? ""
        var perlLines: [String] = [
            "use strict;",
            "my $R=shift @ARGV;",
            "my @pids=@ARGV;",
            "my %seen=map{$_=>1}@pids;",
            "my %SS;",
        ]
        if request.descendantsOf != nil {
            perlLines += [
                "my $root=\"\(walkRoot)\";my $cap=\(processCap);",
                "my(%P,%N,%K);",
                "if(opendir(my $dh,$R)){for my $pid(readdir($dh)){next unless $pid=~/\\A[0-9]+\\z/;next if -d \"$R/$pid/stat\";open(my $sf,\"<\",\"$R/$pid/stat\") or next;local $/;my $st=<$sf>;close($sf);next unless defined $st&&$st=~/\\A([0-9]+) \\((.*)\\) ([^)]*)\\z/s&&$1 eq $pid;my($nm,$tl)=($2,$3);$nm=\"-\" unless $nm=~/\\A[A-Za-z0-9._-]+\\z/;my @fl=split(\" \",$tl);my $pp=$fl[1]//\"\";next unless $pp=~/\\A[0-9]+\\z/;$P{$pid}=$pp;$N{$pid}=$nm;$K{$pp}.=\" $pid\";$SS{$pid}=$fl[19] if defined $fl[19]&&$fl[19]=~/\\A[0-9]+\\z/;}closedir($dh);}",
                "my @Q=($root);my %QS=($root=>1);my $qi=0;",
                "while($qi<@Q){my $cur=$Q[$qi++];if(exists $K{$cur}){for my $kid(split(\" \",$K{$cur})){next if !length($kid)||$QS{$kid}++;push @Q,$kid;}}}",
                "if(@Q-1>$cap){print \"W $root -\\n\";}else{print \"T $root $P{$root} $N{$root}\\n\" if exists $N{$root};for my $i(1..$#Q){my $y=$Q[$i];print \"T $y $P{$y} $N{$y}\\n\";if(!$seen{$y}++){push @pids,$y;}}print \"W $root ok\\n\";}",
            ]
        }
        if request.readsStart {
            perlLines += [
                "for my $p(@pids){my $v=$SS{$p};if(!defined $v){if(!-d \"$R/$p/stat\"&&open(my $sf,\"<\",\"$R/$p/stat\")){local $/;my $st=<$sf>;close($sf);if(defined $st){my $ix=rindex($st,\") \");if($ix>=0){my @fl=split(\" \",substr($st,$ix+2));$v=$fl[19] if defined $fl[19]&&$fl[19]=~/\\A[0-9]+\\z/;}}}}print \"S $p \".(defined $v?$v:\"-\").\"\\n\";}",
            ]
        }
        if request.readsEnvironment {
            perlLines += [
                "my %WE=map{$_=>1}qw(\(request.valuesOf.joined(separator: " ")));",
                "my %NE=map{$_=>1}qw(\(request.namesOf.joined(separator: " ")));",
                "my @PE=qw(\(request.namesWithPrefix.joined(separator: " ")));",
                "for my $p(@pids){my $ep=\"$R/$p/environ\";my $ef;if(-d $ep||!open($ef,\"<\",$ep)){print \"E $p -\\n\";next;}local $/;my $dt=<$ef>;close($ef);if(!defined $dt||!length $dt){print \"E $p -\\n\";next;}my @en=split(/\\0/,$dt,-1);pop @en if @en&&$en[-1] eq \"\";my %G;my $o=\"\";for my $x(@en){my($k,$v)=split(/=/,$x,2);next unless defined $v&&$k=~/\\A[A-Za-z0-9_]+\\z/&&!$G{$k}++;$o.=\"V $p $k \".(length $v?unpack(\"H*\",$v):\"-\").\"\\n\" if $WE{$k};$o.=\"N $p $k\\n\" if length $v&&($NE{$k}||grep{index($k,$_)==0}@PE);}print $o,\"E $p ok\\n\";}",
            ]
        }
        if request.readsOpenFiles {
            perlLines += [
                "for my $p(@pids){my $dp=\"$R/$p/fd\";my $fdh;if(!-r $dp||!-x $dp||!opendir($fdh,$dp)){print \"O $p -\\n\";next;}my @es=grep{$_ ne \".\"&&$_ ne \"..\"}readdir($fdh);closedir($fdh);if(@es>\(openFileCap)){print \"O $p -\\n\";next;}my $o=\"\";for my $nm(@es){my $tg=readlink(\"$dp/$nm\");$o.=\"F $p \".unpack(\"H*\",$tg).\"\\n\" if defined $tg&&substr($tg,0,1) eq \"/\";}if(-r $dp){print $o,\"O $p ok\\n\";}else{print \"O $p -\\n\";}}",
            ]
        }
        if request.readsArguments {
            perlLines += [
                "my %WA=map{$_=>1}qw(\(request.argumentsAmong.joined(separator: " ")));",
                "for my $p(@pids){my $cp=\"$R/$p/cmdline\";my $cf;if(-d $cp||!open($cf,\"<\",$cp)){print \"B $p -\\n\";next;}local $/;my $dt=<$cf>;close($cf);if(!defined $dt||!length $dt){print \"B $p -\\n\";next;}$dt=~s/\\0\\z//;my @ar=split(/\\0/,$dt,-1);my %G;my $o=\"\";for my $v(@ar){$o.=\"A $p \".unpack(\"H*\",$v).\"\\n\" if $WA{$v}&&!$G{$v}++;"
                    + (request.preservesArgumentOrder
                        ? "my($k,$rv)=split(/=/,$v,2);my $rd=$WA{$v}?$v:defined($rv)&&$WA{$k}&&substr($k,0,1) eq \"-\"?\"$k=\":\"\";$rd=\"-\" if !length($rd)&&substr($v,0,1) eq \"-\";$o.=\"R $p \".(length($rd)?unpack(\"H*\",$rd):\"-\").\"\\n\";"
                        : "")
                    + "}print $o,\"B $p ok\\n\";}",
            ]
        }

        var fallback: [String] = []
        if request.readsStart {
            fallback += [
                "sb() {",
                "  awk -v root=\"$R\" -v list=\"$*\" 'BEGIN{n=split(list,P,\" \");for(i=1;i<=n;i++){p=P[i];file=root \"/\" p \"/stat\";ok=(getline st <file);while(ok>0&&(more=(getline ex <file))>0)st=st \"\\n\" ex;close(file);v=\"-\";if(ok==1&&more>=0&&match(st,/\\) [^)]*$/)){split(substr(st,RSTART+2),fl,\" \");if(fl[20]~/^[0-9]+$/)v=fl[20]}print \"S\",p,v}}'",
                "}",
            ]
        }
        if request.readsEnvironment && !singleOpenFilesFastPath {
            fallback += [
                "e() {",
                "  { od -An -v -tx1 <\"$R/$1/environ\" && echo ok; } | awk -v p=\"$1\" '",
                "function d(x,i,s,c){for(i=1;i<length(x);i+=2){c=T[substr(x,i,2)];if(c==\"\")return \"\";s=s c}return s}",
                "function f(){if(m!=\"\"&&!(m in G)){G[m]=1;if(m in W)o=o \"V \" p \" \" m \" \" (v==\"\"?\"-\":v) \"\\n\";if(z&&((m in N)||\(prefixTest(request))))o=o \"N \" p \" \" m \"\\n\"}c++;n=\"\";v=\"\";e=0;z=0;m=\"\"}",
                "BEGIN{x=\"\(nameBytesHex)\";y=\"\(nameBytes)\";for(i=1;i<=length(y);i++)T[substr(x,2*i-1,2)]=substr(y,i,1)",
                (request.valuesOf.map { "W[\"\($0)\"]=1" } + request.namesOf.map { "N[\"\($0)\"]=1" }).joined(separator: ";"),
                "}",
                "$1==\"ok\"{k=1;next}",
                "{for(i=1;i<=NF;i++){b=$i;if(b==\"00\")f();else if(e){z=1;if(m in W)v=v b}else if(b==\"3d\"){e=1;m=d(n)}else n=n b}}",
                "END{if(n!=\"\"||e)f();if(k&&c>0){printf \"%s\",o;print \"E\",p,\"ok\"}else print \"E\",p,\"-\"}",
                "'",
                "}",
            ]
        }
        if request.readsOpenFiles {
            fallback += [
                "readlink_mode=",
                "f() {",
                "  p=$1",
                "  d=$R/$p/fd",
                "  if [ ! -r \"$d\" ] || [ ! -x \"$d\" ] || ! command -v readlink >/dev/null; then printf 'O %s -\\n' \"$p\"; return; fi",
                "  set +f; set -- \"$d\"/*; set -f",
                "  if [ \"$#\" -gt \(openFileCap) ]; then printf 'O %s -\\n' \"$p\"; return; fi",
                "  if [ -z \"$readlink_mode\" ]; then",
                "    if readlink -z /proc/self/exe /proc/self/exe | od -An -v -tx1 | awk '{for(i=1;i<=NF;i++)if($i==\"00\")n++} END{exit n!=2}'; then readlink_mode=batch",
                "    elif readlink -n /proc/self/exe >/dev/null || readlink -n /dev/stdin >/dev/null; then readlink_mode=single",
                "    else readlink_mode=unavailable; fi",
                "  fi",
                "  if [ \"$readlink_mode\" = unavailable ]; then printf 'O %s -\\n' \"$p\"; return; fi",
                "  { if [ \"$readlink_mode\" = batch ]; then readlink -z \"$@\"; else for l in \"$@\"; do readlink -n \"$l\" && printf '\\000'; done; fi | od -An -v -tx1; [ -r \"$d\" ] && echo ok; } | awk -v p=\"$p\" '",
                "$1==\"ok\"{k=1;next}",
                "{for(i=1;i<=NF;i++){if($i==\"00\"){if(substr(v,1,2)==\"2f\")o=o \"F \" p \" \" v \"\\n\";v=\"\"}else v=v $i}}",
                "END{if(k){printf \"%s\",o;print \"O\",p,\"ok\"}else print \"O\",p,\"-\"}",
                "'",
                "}",
            ]
        }
        if request.readsArguments && !singleOpenFilesFastPath {
            fallback += [
                "a() {",
                "  { od -An -v -tx1 <\"$R/$1/cmdline\" && echo ok; } | awk -v p=\"$1\" '",
                "BEGIN{\(request.argumentsAmong.map { "W[\"\(hex($0))\"]=1" }.joined(separator: ";"))}",
                "function r(v,j,q){if(v in W)return v;for(j=1;j<=length(v);j+=2)if(substr(v,j,2)==\"3d\"){q=substr(v,1,j-1);if((q in W)&&substr(q,1,2)==\"2d\")return q \"3d\";break}return substr(v,1,2)==\"2d\"?\"2d\":\"-\"}",
                "function t(){if(v in W)o=o \"A \" p \" \" v \"\\n\";"
                    + (request.preservesArgumentOrder ? "o=o \"R \" p \" \" r(v) \"\\n\";" : "") + "v=\"\"}",
                "$1==\"ok\"{k=1;next}",
                "{for(i=1;i<=NF;i++){c=1;if($i==\"00\")t();else v=v $i}}",
                "END{if(v!=\"\")t();if(k&&c){printf \"%s\",o;print \"B\",p,\"ok\"}else print \"B\",p,\"-\"}",
                "'",
                "}",
            ]
        }
        if request.descendantsOf != nil {
            fallback += [
                "w() {",
                "  q=$1",
                "  set +f; set -- \"$R\"/[0-9]*; set -f",
                "  for d in \"$@\"; do c=${d##*/}; case $c in *[!0-9]*) continue ;; esac; printf '%s\\n' \"$c\"; done | awk -v root=\"$R\" -v r=\"$q\" -v m=\(processCap) '",
                "{pid=$0;file=root \"/\" pid \"/stat\";ok=(getline stat <file);while(ok>0&&(more=(getline extra <file))>0)stat=stat \"\\n\" extra;close(file);if(ok!=1||more<0||index(stat,pid \" (\")!=1||!match(stat,/\\) [^)]*$/))next;tail=substr(stat,RSTART+2);name=substr(stat,1,RSTART-1);sub(/^[^(]*\\(/,\"\",name);if(name!~/^[A-Za-z0-9._-]+$/)name=\"-\";split(tail,fields,\" \");parent=fields[2];if(parent!~/^[0-9]+$/)next;P[pid]=parent;N[pid]=name;K[parent]=K[parent] \" \" pid}",
                "END{Q[1]=r;h=1;e=1;while(h<=e){x=Q[h++];u=split(K[x],A,\" \");for(i=1;i<=u;i++)if(!(A[i] in S)&&A[i]!=r){S[A[i]]=1;Q[++e]=A[i]}}if(e-1>m){print \"W\",r,\"-\";exit}if(r in N)print \"T\",r,P[r],N[r];for(i=2;i<=e;i++){y=Q[i];print \"T\",y,P[y],N[y]}print \"W\",r,\"ok\"}",
                "'",
                "}",
            ]
        }

        var runFallback: [String] = [
            "  all_pids=\"\(pidArgs)\"",
        ]
        if let descRoot = request.descendantsOf {
            runFallback += [
                "  o=$(w \(descRoot))",
                "  printf '%s\\n' \"$o\"",
                "  while read -r k p _; do",
                "    if [ \"$k\" = T ] && [ \"$p\" != \"\(descRoot)\" ]; then",
                "      case \" $all_pids \" in *\" $p \"*) ;; *) all_pids=\"$all_pids $p\" ;; esac",
                "    fi",
                "  done <<EOF",
                "$o",
                "EOF",
            ]
        }
        if request.readsStart {
            runFallback.append("  sb $all_pids")
        }
        if request.readsEnvironment || request.readsOpenFiles || request.readsArguments {
            runFallback.append("  for x in $all_pids; do")
            if request.readsEnvironment { runFallback.append("    e \"$x\"") }
            if request.readsOpenFiles { runFallback.append("    f \"$x\"") }
            if request.readsArguments { runFallback.append("    a \"$x\"") }
            runFallback.append("  done")
        }

        return [
            "R=\(root)",
        ] + fallback + [
            "run_all() {",
            "  P=$(command -v perl)",
            "  if [ -n \"$P\" ] && [ -x \"$P\" ]; then",
            "    \"$P\" -e '",
        ] + perlLines + [
            "    ' -- \"$R\" \(pidArgs) </dev/null",
            "    return",
            "  fi",
        ] + runFallback + [
            "}",
        ]
    }

    private static func macOSReads(
        _ request: Request, singleOpenFilesFastPath: Bool
    ) -> [String] {
        let pidArgs = request.pids.joined(separator: " ")
        let pidCSV = request.pids.joined(separator: ",")
        if singleOpenFilesFastPath, let pid = request.pids.first {
            return [
                "run_all() {",
                "  t=$(TZ=UTC /bin/ps -o lstart= -p \(pid) </dev/null) || t=",
                "  printf 'S %s %s\\n' \(pid) \"${t:--}\"",
                "  /usr/sbin/lsof -nP -a -d 0-65535 -Fn -p \(pid) </dev/null | awk -v p=\(pid) '",
                "substr($0,1,2)==\"n/\"{c++;if(c<=\(openFileCap))o=o \"G \" p \" \" substr($0,2) \"\\n\"}",
                "END{if(c>0&&c<=\(openFileCap)){printf \"%s\",o;print \"O\",p,\"ok\"}else print \"O\",p,\"-\"}",
                "'",
                "}",
            ]
        }

        var lines: [String] = []
        if request.descendantsOf != nil && request.prefersDarwinChildPIDs {
            lines.append(darwinParentList)
        }
        let parents = request.prefersDarwinChildPIDs ? "child_parents \"$1\"" : "/bin/ps -ax -o pid=,ppid= </dev/null"
        var body: [String] = [
            "  all_pids=\"\(pidArgs)\"",
            "  all_csv=\"\(pidCSV)\"",
        ]
        if let root = request.descendantsOf {
            lines += [
                "w() {",
                "  walk_raw=$(\(parents) | awk -v r=\"$1\" -v m=\(processCap) '",
                "{P[$1]=$2;K[$2]=K[$2] \" \" $1}",
                "END{if(!NR){print \"W\",r,\"-\";exit}",
                "Q[1]=r;h=1;e=1;",
                "while(h<=e){x=Q[h++];u=split(K[x],A,\" \");",
                "for(i=1;i<=u;i++)if(!(A[i] in S)&&A[i]!=r){S[A[i]]=1;Q[++e]=A[i]}}",
                "if(e-1>m){print \"W\",r,\"-\";exit}",
                "if(r in P)print \"T\",r,P[r];",
                "for(i=2;i<=e;i++){y=Q[i];print \"T\",y,P[y]}",
                "print \"W\",r,\"ok\"}",
                "')",
                "  tree_csv=",
                "  while read -r wk wc wp; do",
                "    if [ \"$wk\" = T ]; then tree_csv=\"${tree_csv:+${tree_csv},}$wc\"; fi",
                "  done <<EOF",
                "$walk_raw",
                "EOF",
                "  if [ -z \"$tree_csv\" ]; then",
                "    printf '%s\\n' \"$walk_raw\"",
                "    return",
                "  fi",
                "  { printf '%s\\n' \"$walk_raw\"; echo =; /bin/ps -ww -o pid=,ppid=,comm= -p \"$tree_csv\" </dev/null; } | awk '",
                "!b{if($0==\"=\"){b=1;next}if($1==\"T\"){O[++n]=$2;P[$2]=$3}else W=$0;next}",
                "{sub(/^[ \\t]+/,\"\");if(!match($0,/^[0-9]+[ \\t]+[0-9]+[ \\t]+/))next;h=substr($0,1,RLENGTH);c=substr($0,RLENGTH+1);split(h,f,/[ \\t]+/);if(P[f[1]]==f[2]&&!(f[1] in C)){sub(/[ \\t]+$/,\"\",c);sub(/^.*\\//,\"\",c);if(c!~/^[A-Za-z0-9._-]+$/)c=\"-\";C[f[1]]=c}}",
                "END{for(i=1;i<=n;i++){id=O[i];print \"T\",id,P[id],(id in C?C[id]:\"-\")}if(W!=\"\")print W}",
                "'",
                "}",
            ]
            body += [
                "  o=$(w \(root))",
                "  printf '%s\\n' \"$o\"",
                "  while read -r k p _; do",
                "    if [ \"$k\" = T ] && [ \"$p\" != \"\(root)\" ]; then",
                "      case \" $all_pids \" in *\" $p \"*) ;; *) all_pids=\"$all_pids $p\"; all_csv=\"${all_csv:+${all_csv},}$p\" ;; esac",
                "    fi",
                "  done <<EOF",
                "$o",
                "EOF",
            ]
        }
        if request.readsStart {
            body += [
                "  TZ=UTC /bin/ps -o pid=,lstart= -p \"$all_csv\" </dev/null | awk -v list=\"$all_pids\" '",
                "BEGIN{n=split(list,L,\" \")}",
                "{sub(/^[ \\t]+/,\"\");if(match($0,/^[0-9]+[ \\t]+/)){p=substr($0,1,RLENGTH);sub(/[ \\t]+$/,\"\",p);v=substr($0,RLENGTH+1);sub(/[ \\t]+$/,\"\",v);if(v!=\"\")S[p]=v}}",
                "END{for(i=1;i<=n;i++){p=L[i];print \"S\",p,(p in S?S[p]:\"-\")}}",
                "'",
            ]
        }
        if request.readsEnvironment || request.readsArguments {
            var perlLines: [String] = [
                "use strict;",
                "my $b=\"\\0\"x1048576;",
            ]
            if request.readsEnvironment {
                perlLines += [
                    "my %WE=map{($_,1)}qw(\(request.valuesOf.joined(separator: " ")));",
                    "my %NE=map{($_,1)}qw(\(request.namesOf.joined(separator: " ")));",
                    "my @PE=qw(\(request.namesWithPrefix.joined(separator: " ")));",
                    "sub listed{my $k=shift;$NE{$k}||grep{index($k,$_)==0}@PE}",
                ]
            }
            if request.readsArguments {
                perlLines += [
                    "my %WA=map{($_,1)}qw(\(request.argumentsAmong.joined(separator: " ")));",
                ]
            }
            perlLines += [
                "for my $p(@ARGV){",
                "my $m=pack(\"i3\",1,49,$p);my $l=pack(\"Q\",1048576);",
                "if(syscall(202,$m,3,$b,$l,0,0)!=0){"
                    + (request.readsEnvironment ? "print \"E $p -\\n\";" : "")
                    + (request.readsArguments ? "print \"B $p -\\n\";" : "")
                    + "next;}",
                "my $d=substr($b,0,unpack(\"Q\",$l));my $c=unpack(\"i\",$d);",
                "my $r=substr($d,4);$r=~s/^[^\\0]*\\0+//;",
                "my @all=split(/\\0/,$r,-1);",
            ]
            if request.readsEnvironment {
                perlLines += [
                    "my $sk=$c;$sk++ while $sk<@all&&$all[$sk] eq \"\";",
                    "my $bad=0;my $lim=$sk<@all?$sk-1:$#all;",
                    "for my $i(0..$lim){my($k,$v)=split(/=/,$all[$i],2);if(defined $v&&($WE{$k}||listed($k))){$bad=1;last;}}",
                    "if($bad){print \"E $p -\\n\";}else{my $o=\"\";my $n=0;my %G;for my $i($sk..$#all){my $x=$all[$i];last if $x eq \"\";$n++;my($k,$v)=split(/=/,$x,2);next if !defined $v||$G{$k}++;$o.=\"V $p $k \".(length $v?unpack(\"H*\",$v):\"-\").\"\\n\" if $WE{$k};$o.=\"N $p $k\\n\" if length $v&&$k=~/\\A[A-Za-z0-9_]+\\z/&&listed($k);}print $n?\"${o}E $p ok\\n\":\"E $p -\\n\";}",
                ]
            }
            if request.readsArguments {
                perlLines += [
                    "if($c<1||$c>@all){print \"B $p -\\n\";}else{my %G;my $o=\"\";for my $i(0..$c-1){my $x=$all[$i];$o.=\"A $p \".unpack(\"H*\",$x).\"\\n\" if $WA{$x}&&!$G{$x}++;"
                        + (request.preservesArgumentOrder
                            ? "my($k,$v)=split(/=/,$x,2);my $rd=$WA{$x}?$x:defined($v)&&$WA{$k}&&index($k,\"-\")==0?$k.\"=\":\"\";$rd=\"-\" if !length($rd)&&index($x,\"-\")==0;$o.=\"R $p \".(length($rd)?unpack(\"H*\",$rd):\"-\").\"\\n\";"
                            : "")
                        + "}print $o,\"B $p ok\\n\";}",
                ]
            }
            perlLines.append("}")
            body += [
                "  /usr/bin/perl -e '",
            ] + perlLines + [
                "  ' -- $all_pids </dev/null",
            ]
        }
        if request.readsOpenFiles {
            body += [
                "  /usr/sbin/lsof -nP -a -d 0-65535 -Fpn -p \"$all_csv\" </dev/null | awk -v list=\"$all_pids\" '",
                "BEGIN{n=split(list,L,\" \")}",
                "substr($0,1,1)==\"p\"{cur=substr($0,2);next}",
                "substr($0,1,2)==\"n/\"&&cur!=\"\"{c[cur]++;if(c[cur]<=\(openFileCap))o[cur]=o[cur] \"G \" cur \" \" substr($0,2) \"\\n\"}",
                "END{for(i=1;i<=n;i++){p=L[i];if(c[p]>0&&c[p]<=\(openFileCap)){printf \"%s\",o[p];print \"O\",p,\"ok\"}else print \"O\",p,\"-\"}}",
                "'",
            ]
        }
        return lines + ["run_all() {"] + body + ["}"]
    }

    /// libproc's parent query returns a count of PIDs. Collect the same bounded tree
    /// twice and verify the parent of every listed PID. Emit rows only after those
    /// checks, so the existing parser cannot accept part of a changing tree.
    private static var darwinParentList: String {
        #"""
        child_parents() {
          rows=$(python3 -I - "$1" \#(processCap) <<'HEELER_DEVIN_CHILDREN'
        import ctypes
        import subprocess
        import sys

        root, cap = map(int, sys.argv[1:])
        try:
            children = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True).proc_listchildpids
        except (AttributeError, OSError):
            sys.exit(1)
        children.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_int)
        children.restype = ctypes.c_int
        try:
            def walk():
                parents = {root: None}
                queue = [root]
                buffer = (ctypes.c_int * (cap + 1))()
                for parent in queue:
                    ctypes.set_errno(0)
                    count = children(parent, buffer, ctypes.sizeof(buffer))
                    if ctypes.get_errno() or count < 0:
                        raise ValueError("Child PID query unavailable")
                    if count > cap or len(queue) - 1 + count > cap:
                        raise ValueError("Process limit exceeded")
                    for child in buffer[:count]:
                        if child <= 0 or child in parents:
                            raise ValueError("Process tree changed")
                        parents[child] = parent
                        queue.append(child)
                return parents

            parents = walk()
            rows = subprocess.check_output(
                ["/bin/ps", "-o", "pid=,ppid=", "-p", ",".join(map(str, parents))],
                stdin=subprocess.DEVNULL).splitlines()
            current = dict(tuple(map(int, row.split())) for row in rows)
            if (current.keys() != parents.keys() or len(rows) != len(parents)
                    or any(current[pid] != ppid for pid, ppid in parents.items() if pid != root)
                    or walk() != parents):
                raise ValueError("Process tree changed")
        except (OSError, ValueError, subprocess.CalledProcessError):
            sys.exit(3)
        for pid, ppid in current.items():
            print(pid, ppid)
        HEELER_DEVIN_CHILDREN
          ) && { printf '%s\n' "$rows"; return; }
          # A changed, oversized or unreadable tree supplies no usable rows.
          [ "$?" -eq 3 ] && return
          # Hosts without Python or libproc can still use the complete numeric table.
          /bin/ps -ax -o pid=,ppid= </dev/null
        }
        """#
    }

    private static func prefixTest(_ request: Request) -> String {
        guard !request.namesWithPrefix.isEmpty else { return "0" }
        return request.namesWithPrefix.map { "index(m,\"\($0)\")==1" }.joined(separator: "||")
    }

    private static func unavailableReads(_ request: Request) -> [String] {
        var run: [String] = []
        for pid in request.pids {
            if request.readsStart { run.append("  s \(pid)") }
            if request.readsEnvironment { run.append("  e \(pid)") }
            if request.readsOpenFiles { run.append("  f \(pid)") }
            if request.readsArguments { run.append("  a \(pid)") }
        }
        if let root = request.descendantsOf {
            run.append("  w \(root)")
        }
        return [
            "s() { printf 'S %s -\\n' \"$1\"; }",
            "e() { printf 'E %s -\\n' \"$1\"; }",
            "f() { printf 'O %s -\\n' \"$1\"; }",
            "w() { printf 'W %s -\\n' \"$1\"; }",
            "a() { printf 'B %s -\\n' \"$1\"; }",
            "run_all() {",
        ] + (run.isEmpty ? ["  :"] : run) + [
            "}",
        ]
    }

    /// The bytes a variable name the script reports may hold, and their hex.
    private static let nameBytes =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"
    private static let nameBytesHex = nameBytes.utf8.map { String(format: "%02x", $0) }.joined()

    package static func beginMarker(_ nonce: String) -> String { "__HEELER_PROC_BEGIN_\(nonce)" }
    package static func endMarker(_ nonce: String) -> String { "__HEELER_PROC_END_\(nonce)" }

    package static func isProcessID(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return !bytes.isEmpty && bytes.count <= 10 && bytes[0] != UInt8(ascii: "0")
            && bytes.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }

    package static func isVariableName(_ text: String) -> Bool {
        guard let first = text.utf8.first, !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first)
        else { return false }
        return text.utf8.allSatisfy { nameBytes.utf8.contains($0) }
    }

    package static func isArgumentWord(_ text: String) -> Bool {
        !text.isEmpty
            && text.utf8.allSatisfy { nameBytes.utf8.contains($0) || "-=".utf8.contains($0) }
    }

    private static func hex(_ text: String) -> String {
        text.utf8.map { String(format: "%02x", $0) }.joined()
    }

    private static func isProcRoot(_ text: String) -> Bool {
        text.hasPrefix("/")
            && text.utf8.allSatisfy { byte in
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                    || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                    || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                    || "/._-".utf8.contains(byte)
            }
    }

    // MARK: Parse

    /// Facts for each requested pid. Throws ``MalformedOutput`` unless the
    /// output runs from this nonce's begin marker to its end marker and
    /// answers everything the request asked.
    package static func parse(
        stdout: Data, nonce: String, request: Request
    ) throws -> [String: Facts] {
        let lines = stdout.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        guard let begin = lines.firstIndex(of: beginMarker(nonce)),
            let end = lines.lastIndex(of: endMarker(nonce)), begin < end
        else { throw MalformedOutput() }

        var facts: [String: Facts] = [:]
        var answered: Set<String> = []
        var readable: Set<String> = []
        var values: [String: [String: Variable]] = [:]
        var names: [String: Set<String>] = [:]
        var listed: Set<String> = []
        var files: [String: [String]] = [:]
        var arguments: [String: Set<String>] = [:]
        var vectors: [String: [String]] = [:]
        var argumentsRead: Set<String> = []
        var known = request.pids
        var walked: [String] = []
        let root = request.descendantsOf
        for line in lines[(begin + 1)..<end] where !line.isEmpty {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count == 3, known.contains(fields[1]) || (fields[0] == "T" && root != nil) else {
                throw MalformedOutput()
            }
            let pid = fields[1]
            switch fields[0] {
            case "T":
                let parts = fields[2].split(separator: " ", omittingEmptySubsequences: false)
                guard root != nil, isProcessID(pid), parts.count == 2, isDigits(parts[0]) else {
                    throw MalformedOutput()
                }
                if !known.contains(pid) {
                    known.append(pid)
                    walked.append(pid)
                }
                facts[pid, default: Facts()].parent = String(parts[0])
                facts[pid, default: Facts()].name = String(parts[1])
            case "W":
                guard pid == root, fields[2] == "ok" || fields[2] == "-" else { throw MalformedOutput() }
                if fields[2] == "ok" { facts[pid, default: Facts()].descendants = .value(walked) }
                answered.insert("W \(pid)")
            case "S":
                guard let start = startReading(fields[2]) else { throw MalformedOutput() }
                facts[pid, default: Facts()].start = start
                answered.insert("S \(pid)")
            case "V":
                let parts = fields[2].split(separator: " ", omittingEmptySubsequences: false)
                guard parts.count == 2, request.valuesOf.contains(String(parts[0])),
                    let bytes = bytes(fromHex: parts[1])
                else { throw MalformedOutput() }
                values[pid, default: [:]][String(parts[0])] =
                    String(data: bytes, encoding: .utf8).map(Variable.value) ?? .unavailable
            case "N":
                guard request.namesOf.contains(fields[2])
                    || (isVariableName(fields[2]) && request.namesWithPrefix.contains(where: fields[2].hasPrefix))
                else { throw MalformedOutput() }
                names[pid, default: []].insert(fields[2])
            case "E":
                guard fields[2] == "ok" || fields[2] == "-" else { throw MalformedOutput() }
                if fields[2] == "ok" { readable.insert(pid) }
                answered.insert("E \(pid)")
            case "F":
                guard let bytes = bytes(fromHex: Substring(fields[2])) else {
                    throw MalformedOutput()
                }
                // A path that is not UTF-8 is no path a caller could name.
                if let path = String(data: bytes, encoding: .utf8) {
                    files[pid, default: []].append(path)
                }
            case "G":
                if let path = String(data: lsofName(fields[2]), encoding: .utf8) {
                    files[pid, default: []].append(path)
                }
            case "O":
                guard fields[2] == "ok" || fields[2] == "-" else { throw MalformedOutput() }
                if fields[2] == "ok" { listed.insert(pid) }
                answered.insert("O \(pid)")
            case "A":
                guard let bytes = bytes(fromHex: Substring(fields[2])),
                    let argument = String(data: bytes, encoding: .utf8), request.argumentsAmong.contains(argument)
                else { throw MalformedOutput() }
                arguments[pid, default: []].insert(argument)
            case "R":
                guard request.preservesArgumentOrder,
                    let bytes = bytes(fromHex: Substring(fields[2])), let argument = String(data: bytes, encoding: .utf8),
                    argument.isEmpty || argument == "-" || request.argumentsAmong.contains(argument)
                        || (argument.hasPrefix("-") && argument.hasSuffix("=")
                            && request.argumentsAmong.contains(String(argument.dropLast())))
                else { throw MalformedOutput() }
                vectors[pid, default: []].append(argument)
            case "B":
                guard fields[2] == "ok" || fields[2] == "-" else { throw MalformedOutput() }
                if fields[2] == "ok" { argumentsRead.insert(pid) }
                answered.insert("B \(pid)")
            default:
                throw MalformedOutput()
            }
        }
        if let root, !answered.contains("W \(root)") { throw MalformedOutput() }
        for pid in known {
            if request.readsStart, !answered.contains("S \(pid)") { throw MalformedOutput() }
            if request.readsEnvironment, !answered.contains("E \(pid)") { throw MalformedOutput() }
            if request.readsOpenFiles, !answered.contains("O \(pid)") { throw MalformedOutput() }
            if request.readsArguments, !answered.contains("B \(pid)") { throw MalformedOutput() }
            var fact = facts[pid] ?? Facts()
            if listed.contains(pid) { fact.openFiles = .value(files[pid] ?? []) }
            if argumentsRead.contains(pid) { fact.arguments = .value(arguments[pid] ?? []) }
            if argumentsRead.contains(pid), let vector = vectors[pid] { fact.argumentVector = .value(vector) }
            let isReadable = readable.contains(pid)
            for name in request.valuesOf {
                fact.variables[name] = isReadable ? values[pid]?[name] ?? .unset : .unavailable
            }
            if isReadable, !request.namesOf.isEmpty || !request.namesWithPrefix.isEmpty {
                fact.nonEmptyNames = .value(names[pid] ?? [])
            }
            facts[pid] = fact
        }
        return facts
    }

    /// `-` is an empty value.
    private static func bytes(fromHex text: Substring) -> Data? {
        if text == "-" { return Data() }
        let digits = Array(text.utf8)
        guard !digits.isEmpty, digits.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = hexDigit(digits[index]), let low = hexDigit(digits[index + 1]) else {
                return nil
            }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    private static func hexDigit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        default: nil
        }
    }

    /// The whole seconds since the epoch of a macOS start, which the script reads in
    /// UTC. `Sun Nov  1 22:42:20 2026` is 1793572940. Nil for any other form, such as
    /// Linux's clock ticks.
    package static func macOSStartSeconds(_ start: String) -> Int64? {
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let parts = start.split(separator: " ")
        guard parts.count == 5, let month = months.firstIndex(of: String(parts[1])), let day = Int(parts[2]),
            let year = Int(parts[4])
        else { return nil }
        let time = parts[3].split(separator: ":").compactMap { Int($0) }
        guard time.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let components = DateComponents(
            year: year, month: month + 1, day: day, hour: time[0], minute: time[1], second: time[2])
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return nil }
        return Int64(date.timeIntervalSince1970)
    }

    /// Clock ticks from Linux's stat, or `ps -o lstart=` from macOS with the
    /// padding it ends in removed.
    private static func startReading(_ text: String) -> Reading<String>? {
        if text == "-" { return .unavailable }
        var trimmed = Substring(text)
        while trimmed.hasSuffix(" ") { trimmed.removeLast() }
        if isDigits(trimmed) { return .value(String(trimmed)) }
        let parts = trimmed.split(separator: " ")
        let time = parts.count == 5 ? parts[3].split(separator: ":") : []
        guard parts.count == 5, parts[0].count == 3, parts[1].count == 3,
            parts[2].count <= 2, isDigits(parts[2]), parts[4].count == 4, isDigits(parts[4]),
            time.count == 3, time.allSatisfy({ $0.count == 2 && isDigits($0) })
        else { return nil }
        return .value(String(trimmed))
    }

    private static func isDigits(_ text: Substring) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }

    /// Undoes what `lsof -F` does to a name under `LC_ALL=C`: `\\`, `\n`,
    /// `\t`, `\r`, `\b`, `\f` and `\xHH`. It leaves a literal `^` alone, so a
    /// control byte it writes as `^A` cannot be told from those two characters
    /// and stays as written.
    private static func lsofName(_ text: String) -> Data {
        let input = Array(text.utf8)
        var output = Data(capacity: input.count)
        var index = 0
        while index < input.count {
            let byte = input[index]
            guard byte == UInt8(ascii: "\\"), index + 1 < input.count else {
                output.append(byte)
                index += 1
                continue
            }
            let next = input[index + 1]
            if let plain = lsofEscapes[next] {
                output.append(plain)
                index += 2
            } else if next == UInt8(ascii: "x"), index + 3 < input.count,
                let high = hexDigit(input[index + 2]), let low = hexDigit(input[index + 3])
            {
                output.append(high << 4 | low)
                index += 4
            } else {
                output.append(byte)
                index += 1
            }
        }
        return output
    }

    private static let lsofEscapes: [UInt8: UInt8] = [
        UInt8(ascii: "\\"): UInt8(ascii: "\\"),
        UInt8(ascii: "n"): 0x0A,
        UInt8(ascii: "t"): 0x09,
        UInt8(ascii: "r"): 0x0D,
        UInt8(ascii: "b"): 0x08,
        UInt8(ascii: "f"): 0x0C,
    ]
}
