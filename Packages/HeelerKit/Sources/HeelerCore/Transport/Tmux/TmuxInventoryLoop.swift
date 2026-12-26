import Foundation

/// The loop that follows a tmux server's inventory (ADR 0045). Pure: it builds
/// one script for one long exec and reads what the script keeps printing.
///
/// Once a second the script asks `list-panes -a` and prints the answer only
/// when it changed, between two marker lines, plus a line every few seconds
/// that says it is alive. With a snapshot it prints the arguments of the
/// process leading a pane's foreground process group, but only for a pane that
/// is new, or whose foreground command or the program its `@heeler-status`
/// names changed since the script last looked. It stops when the server stops
/// answering, and when its standard input closes, as it does when the app
/// closes the exec. Every tmux command carries `-N` and `-S`, so it never
/// starts a server.
///
/// A row is a line of ids and numbers, then the names and other free text as
/// space-separated `#{q:...}` fields ending in ` .`, since a directory or an
/// option can hold spaces, tabs, newlines, `$` variables or control bytes (and
/// tmux 3.4/3.5a run `strvis` over printed text).
///
/// `scripts/test-tmux-inventory-loop.py` runs the script through real shells
/// against a real tmux.
package enum TmuxInventoryLoop {
    package struct Header: Equatable, Sendable {
        package var kernel: String?
        package var shell: String?
        package var versionLine: String?

        package init(kernel: String? = nil, shell: String? = nil, versionLine: String? = nil) {
            self.kernel = kernel
            self.shell = shell
            self.versionLine = versionLine
        }
    }

    package enum Event: Equatable, Sendable {
        case inventory(TmuxInventory)
        /// The loop is running and nothing changed.
        case alive
        /// The server stopped answering, and the loop with it.
        case gone
    }

    package static let heartbeatTicks = 5
    package static let titleTicks = 10
    package static let quietNameCheckTicks = 3
    package static let silenceLimit = Duration.seconds(30)
    package static let argumentBytes = 4096

    // MARK: Format

    /// The row's first line, tab-separated: what cannot hold a tab or a newline.
    private static let fixedFields = [
        "#{pid}", "#{start_time}", "#{session_id}", "#{window_id}", "#{window_index}",
        "#{pane_id}", "#{pane_index}", "#{pane_pid}", "#{pane_width}", "#{pane_height}",
        "#{pane_dead}", "#{pane_pipe}", "#{automatic-rename}",
    ]
    /// What follows it, each shell-quoted (`#{q:...}`) and followed by a space.
    private static let textFields = [
        "session_name", "window_name", "pane_current_command", "pane_current_path",
        "@heeler-status", "@heeler-session", "@heeler-pipe", "@heeler-attach", "@heeler-worktree",
        "@heeler-chat", "@heeler-agent-name", "@heeler-lead",
    ]
    private static let titleField = "#{?#{==:#{pane_title},#{host}},,#{q:pane_title}}"
    fileprivate static var fixedFieldCount: Int { fixedFields.count }
    fileprivate static var textFieldCount: Int { textFields.count + 1 }
    /// A row whose text is longer than this is not one.
    fileprivate static let rowTextLimit = 1 << 20

    /// Shared by the name writer and reader, even across different login locales.
    package static let processStamp = #"LC_ALL=C TZ=UTC ps -p "$owner" -o lstart= | LC_ALL=C tr -cd '[:alnum:]'"#

    /// What `list-panes -a -F` is given. A ` .` ends each row, so empty trailing
    /// fields and trailing newlines survive the shell's command substitution. A
    /// `;` would not do: tmux takes one that ends an argument for the end of the
    /// command.
    package static let format: String =
        fixedFields.joined(separator: "\t")
        + "\n" + (textFields.map { "#{q:\($0)}" } + [titleField]).joined(separator: " ") + " ."

    package static let changeFormat: String =
        fixedFields.joined(separator: "\t")
        + "\n" + textFields.map { "#{q:\($0)}" }.joined(separator: " ") + " ."

    // MARK: Script

    /// A script for `/bin/sh -s`, which must be its whole standard input until
    /// the exec is closed: it is one group, so the shell has read all of it
    /// before the loop starts and before anything waits for that input to end.
    package static func script(
        executable: String,
        socket: String,
        nonce: String,
        includeHeader: Bool = false
    ) -> String {
        ([
            "{",
            "LC_ALL=C",
            "export LC_ALL",
            "set -f",
            "t=\(quoted(executable))",
            "s=\(quoted(socket))",
            "n=\(quoted(nonce))",
            "F=\(quoted(format))",
            "K=\(quoted(changeFormat))",
            "P=/usr/bin/perl",
        ] + argumentReader + watcher(includeHeader: includeHeader) + [
            #"{ w; kill "$$"; } </dev/null 2>/dev/null &"#,
            "p=$!",
            "read -r x",
            #"kill "$p" 2>/dev/null"#,
            "exit 0",
            "}",
        ]).joined(separator: "\n") + "\n"
    }

    /// POSIX awk helper `qf()` reading one `#{q:...}` + space field from `s` at
    /// `u`..`e` into `v`, unescaping `format_quote_shell` (with the `{`, `}`, tab
    /// and newline tmux 3.8 added to it) and tmux 3.4/3.5a `strvis`.
    fileprivate static let awkQuotedFieldFunction =
        #"function qf(r,b,c,d,k){r="";while(u<=e){b=0;while(u<=e&&substr(s,u,1)=="\\"){b++;u++}if(u>e)return 0;c=substr(s,u,1);if(b==0){if(c==" "){u++;v=r;return 1}if(index("|&;<>()$`\"\047*?[#=%",c))return 0;r=r c;u++;continue}if(c=="$"){for(k=int((b-1)/2);k>0;k--)r=r"\\";r=r"$";u++;continue}for(k=int(b/2);k>0;k--)r=r"\\";if(b%2==0)continue;if(index("|&;<>(){}`\"\047*?[# =%\n\t",c)){r=r c;u++;continue}if(c=="a"){r=r sprintf("%c",7);u++;continue}if(c=="b"){r=r sprintf("%c",8);u++;continue}if(c=="f"){r=r sprintf("%c",12);u++;continue}if(c=="r"){r=r sprintf("%c",13);u++;continue}if(c=="v"){r=r sprintf("%c",11);u++;continue}d=substr(s,u,3);if(d~/^[0-7][0-7][0-7]$/&&d!="000"){r=r sprintf("%c",substr(d,1,1)*64+substr(d,2,1)*8+substr(d,3,1));u+=3;continue}return 0}return 0}"#

    private static func perlWatcher(includeHeader: Bool) -> [String] {
        let fixed = fixedFieldCount
        let texts = textFieldCount
        let lastNonTitle = texts - 2
        let hdrFlag = includeHeader ? "1" : "0"
        return [
            #"if [ -x "$P" ]; then"#,
            #""$P" -e '"#,
            "use strict;",
            "my ($t,$s,$n,$F,$kern,$sh,$hdr)=@ARGV;",
            "my $ppid=getppid();",
            "$|=1;binmode STDOUT;",
            "$SIG{PIPE}=sub{exit 0};$SIG{TERM}=sub{exit 0};",
            "if($hdr){",
            "print \"$n header kernel $kern\\n\" or exit 0;",
            "print \"$n header shell $sh\\n\" or exit 0;",
            "my $v=\"\";if(open(my $vh,\"-|\",$t,\"-V\")){$v=<$vh>//\"\";close($vh);chomp $v;}",
            "print \"$n header version $v\\n\" or exit 0;",
            "}",
            "my ($buf,$u,$e);",
            "sub qf{my $r=\"\";while($u<$e){my $b=0;while($u<$e&&substr($buf,$u,1) eq \"\\\\\"){$b++;$u++}return undef if $u>=$e;my $c=substr($buf,$u,1);if($b==0){if($c eq \" \"){$u++;return $r}return undef if index(\"|&;<>()\\$`\\\"\\x27*?[#=%\",$c)>=0;$r.=$c;$u++;next}if($c eq \"\\$\"){$r.=\"\\\\\"x int(($b-1)/2);$r.=\"\\$\";$u++;next}$r.=\"\\\\\"x int($b/2);next if $b%2==0;if(index(\"|&;<>(){}`\\\"\\x27*?[# =%\\n\\t\",$c)>=0){$r.=$c;$u++;next}if($c eq \"a\"){$r.=\"\\a\";$u++;next}if($c eq \"b\"){$r.=\"\\b\";$u++;next}if($c eq \"f\"){$r.=\"\\f\";$u++;next}if($c eq \"r\"){$r.=\"\\r\";$u++;next}if($c eq \"v\"){$r.=\"\\x0b\";$u++;next}my $d=substr($buf,$u,3);if($d=~/\\A[0-7]{3}\\z/&&$d ne \"000\"){$r.=chr(oct($d));$u+=3;next}return undef}return undef}",
            "my $argbuf=\"\\0\"x1048576;",
            "sub read_args{my($need)=@_;return unless @$need;if($kern eq \"Linux\"){for my $it(@$need){my($q,$pp)=@$it;my($x,$g)=(\"-\",\"-\");if(open(my $sf,\"<\",\"/proc/$pp/stat\")){local $/;my $st=<$sf>;close($sf);if(defined $st&&$st=~/\\A.*\\) (.*)\\z/s){my @sf=split(\" \",$1);my $tg=$sf[5]//\"\";if($tg=~/\\A[1-9][0-9]*\\z/&&-r \"/proc/$tg/stat\"){$g=$tg;if(open(my $cf,\"<\",\"/proc/$tg/cmdline\")){my $cb=\"\";read($cf,$cb,\(argumentBytes));close($cf);$x=unpack(\"H*\",$cb) if length $cb;}}}}print \"A $q $x\\n\" or exit 0;}}elsif($kern eq \"Darwin\"){my %up=map{$_->[1]=>1}@$need;my $pl=join(\",\",keys %up);my %tg;if(open(my $ph,\"-|\",\"/bin/ps\",\"-o\",\"pid=,tpgid=\",\"-p\",$pl)){while(my $ln=<$ph>){$ln=~s/\\A\\s+//;my @pf=split(/\\s+/,$ln);$tg{$pf[0]}=$pf[1] if @pf==2&&$pf[1]=~/\\A[0-9]+\\z/&&$pf[1]>0;}close($ph);}for my $it(@$need){my($q,$pp)=@$it;my $g=$tg{$pp}//\"-\";my($x,$ak)=(\"-\",\"A\");if($g ne \"-\"){my $m=pack(\"i3\",1,49,$g);my $nl=pack(\"Q\",1048576);if(syscall(202,$m,3,$argbuf,$nl,0,0)==0){my $d=substr($argbuf,0,unpack(\"Q\",$nl));my $c=unpack(\"i\",$d);my $rr=substr($d,4);$rr=~s/^[^\\0]*\\0+//;my @a=split(/\\0/,$rr,-1);if($c>=1&&$c<=@a){my $v=substr(join(\"\\0\",splice(@a,0,$c)),0,\(argumentBytes));$x=unpack(\"H*\",$v) if length $v;}}if($x eq \"-\"){if(open(my $ah,\"-|\",\"/bin/ps\",\"-ww\",\"-o\",\"args=\",\"-p\",$g)){local $/;my $at=<$ah>;close($ah);if($?==0&&defined $at){chomp $at;$at=substr($at,0,\(argumentBytes));if(length $at){$x=unpack(\"H*\",$at);$ak=\"a\";}}}}}print \"$ak $q $x\\n\" or exit 0;}}else{for my $it(@$need){print \"A $it->[0] -\\n\" or exit 0;}}}",
            "sub check_names{my($tr)=@_;return \"\" unless @$tr;my %up;for my $it(@$tr){$up{$it->[1]}=1;$up{$it->[2]}=1;}my $pl=join(\",\",keys %up);local $ENV{TZ}=\"UTC\";local $ENV{LC_ALL}=\"C\";my(%T,%L);if(open(my $ph,\"-|\",\"ps\",\"-o\",\"pid=,tpgid=,lstart=\",\"-p\",$pl)){while(my $ln=<$ph>){$ln=~s/\\A\\s+//;my @pf=split(/\\s+/,$ln);if(@pf>=3){$T{$pf[0]}=$pf[1];my $ls=join(\"\",@pf[2..$#pf]);$ls=~s/[^A-Za-z0-9]//g;$L{$pf[0]}=$ls;}}close($ph);}my $out=\"\";for my $it(@$tr){if(($T{$it->[1]}//\"\") eq $it->[2]&&($L{$it->[2]}//\"\") eq $it->[3]){$out.=\"N $it->[0] $it->[4] $it->[5]\\n\";}}return $out;}",
            "my($first,$o,$last_raw,$shown,$prev_names,$active,$quiet)=(1,\"\",\"\",\"\",\"\",0,0);",
            "my(%G,@tracked);",
            "my $now=time();my($hb_at,$title_at,$name_at)=($now,$now,$now);",
            "while(1){",
            "last if getppid()!=$ppid;",
            "open(my $lh,\"-|\",$t,\"-N\",\"-u\",\"-S\",$s,\"list-panes\",\"-a\",\"-F\",$F) or last;",
            "my $rows;{local $/;$rows=<$lh>;}close($lh);last if $?!=0;$rows=\"\" unless defined $rows;$rows=~s/\\n+\\z//;",
            "$now=time();",
            "my($changed,$struct_changed,@need)=(0,0);",
            "if($first||$rows ne $last_raw){",
            "$buf=$rows.\"\\n\";$e=length($buf);my $p=0;my $chg=\"\";my(%D,%nextG,@nextTr);my $act=0;",
            "while($p<$e){my $j=index($buf,\"\\n\",$p);last if $j<0;my $h=substr($buf,$p,$j-$p);$p=$j+1;my @f=split(/\\t/,$h,-1);next if @f!=\(fixed);my $okf=1;for my $q(0..\(fixed - 1)){if($q!=2&&$q!=3&&$q!=5&&$f[$q]!~/\\A[0-9]+\\z/&&!($q==7&&$f[7] eq \"\")){$okf=0;last}}next if !$okf||$f[2]!~/\\A\\$[0-9]+\\z/||$f[3]!~/\\A@[0-9]+\\z/||$f[5]!~/\\A%[0-9]+\\z/;my $ts=$p;$u=$p;my @tv;my($okt,$bt)=(1,$u);for my $q(0..\(texts - 1)){my $v=qf();if(!defined $v){$okt=0;last}$tv[$q]=$v;$bt=$u if $q==\(lastNonTitle);}next if !$okt||substr($buf,$u,2) ne \".\\n\";$p=$u+2;$chg.=$h.\"\\n\".substr($buf,$ts,$bt-$ts).\".\\n\";next if $D{$f[5]}++;my($cm,$st,$ap)=($tv[2],$tv[4],\"\");for my $w(split(/[ :;,\\t\\n]+/,$st)){$ap=substr($w,4) if substr($w,0,4) eq \"app=\";$act=1 if $f[10] eq \"0\"&&($w eq \"state=working\"||$w eq \"state=blocked\");}if($f[7] ne \"\"&&$tv[10]=~/\\A([0-9]+):([A-Za-z0-9]+):([a-z0-9_-]+):([a-z][a-z0-9_-]*)\\z/&&length($4)<=32){push @nextTr,[$f[5],$f[7],$1,$2,$3,$4];}$cm=~s/[^!-~]/?/g;$ap=~s/[^!-~]/?/g;my $sg=\"$f[7]:$f[10]:$cm:$ap\";$nextG{$f[5]}=$sg;if($f[10] eq \"0\"&&$f[7] ne \"\"&&(!exists $G{$f[5]}||$G{$f[5]} ne $sg)){push @need,[$f[5],$f[7]];}}",
            "$last_raw=$rows;$active=$act;",
            "if($first||$chg ne $o){$changed=1;$struct_changed=1;$o=$chg;$shown=$rows;%G=%nextG;@tracked=@nextTr;$title_at=$now;}",
            "elsif(($now-$title_at)>=6){$title_at=$now;if($rows ne $shown){$changed=1;$shown=$rows;%G=%nextG;@tracked=@nextTr;}}",
            "}elsif(($now-$title_at)>=6){$title_at=$now;if($rows ne $shown){$changed=1;$shown=$rows;}}",
            "my $names=$prev_names;",
            "if(@tracked){if($first||$struct_changed||($now-$name_at)>=6){$name_at=$now;$names=check_names(\\@tracked);}}else{$names=\"\";$name_at=$now;}",
            "if($changed||$names ne $prev_names){",
            "print \"$n begin\\n$shown\\n$n argv\\n\" or exit 0;",
            "read_args(\\@need) if @need;",
            "print $names or exit 0 if length $names;",
            "print \"$n end\\n\" or exit 0;",
            "$prev_names=$names;$first=0;$hb_at=$now;$quiet=0;",
            "}else{$quiet++;if(($now-$hb_at)>=5){print \"$n alive\\n\" or exit 0;$hb_at=$now;}}",
            "my $max_sl=$active?2:4;my $sl=$quiet>=10?$max_sl:($quiet>=5?($max_sl<2?$max_sl:2):1);",
            "select(undef,undef,undef,$sl);",
            "}",
            "print \"$n gone\\n\";",
            #"' -- "$t" "$s" "$n" "$F" "$k" "${SHELL:-}" \#(hdrFlag) &"#,
            "wp=$!",
            #"trap 'kill "$wp" 2>/dev/null; exit 0' TERM INT HUP"#,
            #"wait "$wp""#,
            "trap - TERM INT HUP",
            "return 0",
            "fi",
        ]
    }

    private static func watcher(includeHeader: Bool) -> [String] {
        let fixed = fixedFieldCount
        let texts = textFieldCount
        let lastNonTitle = texts - 1
        let headerLines: [String] = includeHeader
            ? [
                #"printf '%s header kernel %s\n' "$n" "$k" || return 0"#,
                #"printf '%s header shell %s\n' "$n" "${SHELL:-}" || return 0"#,
                #"printf '%s header version %s\n' "$n" "$("$t" -V 2>/dev/null </dev/null | sed -n 1p)" || return 0"#,
            ]
            : []
        return [
            "w() {",
            "k=$(uname -s 2>/dev/null)",
        ] + perlWatcher(includeHeader: includeHeader) + [
            "nl='\n'",
            "o=",
            "g=",
            "tracked=",
            "trackedPids=",
            "previousNames=",
            "rows=",
            "lastRaw=",
            "shownRows=",
            "active=",
            "f=1",
            "hb=0",
            "jt=0",
            "nt=0",
            "qt=0",
        ] + headerLines + [
            "while :; do",
            #"rows=$("$t" -N -u -S "$s" list-panes -a -F "$F" 2>/dev/null </dev/null) || break"#,
            "changed=",
            "structChanged=",
            "needArgs=",
            #"if [ -n "$f" ] || [ "$rows" != "$lastRaw" ]; then"#,
            #"r=$({ printf '%s\n' "$g"; printf '%s body\n' "$n"; printf '%s\n' "$rows"; } | awk -v n="$n" '"#,
            awkQuotedFieldFunction,
            #"!b{if($0==n" body")b=1;else if(NF==2)G[$1]=$2;next}"#,
            #"{s=s $0 "\n"}"#,
            "END{p=1;e=length(s);act=0;pl=\"\"",
            #"while(p<=e){j=index(substr(s,p,512),"\n");if(!j)break"#,
            "h=substr(s,p,j-1);p+=j",
            #"if(split(h,f,"\t")!=\#(fixed))continue"#,
            #"k=1;for(q=1;q<=\#(fixed);q++)if(q!=3&&q!=4&&q!=6&&f[q]!~/^[0-9]+$/&&!(q==8&&f[8]==""))k=0"#,
            #"if(!k||f[3]!~/^\$[0-9]+$/||f[4]!~/^@[0-9]+$/||f[6]!~/^%[0-9]+$/)continue"#,
            "ts=p;u=p;ok=1;bt=u;for(q=1;q<=\(texts);q++){if(!qf()){ok=0;break}t[q]=v;if(q==\(lastNonTitle))bt=u}",
            #"if(!ok||substr(s,u,2)!=".\n")continue"#,
            "c=t[3];a=t[5];p=u+2",
            ##"print "C",h;print "C",substr(s,ts,bt-ts)".""##,
            "if(f[6] in D)continue",
            #"D[f[6]]=1;x="";m=split(a,w,/[ :;,\t\n]/);for(q=1;q<=m;q++){if(substr(w[q],1,4)=="app=")x=substr(w[q],5);if(f[11]=="0"&&(w[q]=="state=working"||w[q]=="state=blocked"))act=1}"#,
            #"if(f[8]!=""&&t[11]~/^[0-9]+:[A-Za-z0-9]+:[a-z0-9_-]+:[a-z][a-z0-9_-]*$/&&split(t[11],vname,":")==4&&length(vname[4])<=32){print "N",f[6],f[8],vname[1],vname[2],vname[3],vname[4];if(!PS[f[8]]++)pl=(pl?pl",":"")f[8];if(!PS[vname[1]]++)pl=(pl?pl",":"")vname[1]}"#,
            #"gsub(/[^!-~]/,"?",c);gsub(/[^!-~]/,"?",x)"#,
            #"g=f[8]":"f[11]":"c":"x"#,
            #"print "S",f[6],g"#,
            #"if(f[11]=="0"&&f[8]!=""&&G[f[6]]!=g)print "R",f[6],f[8]}"#,
            #"print "P",pl;print "A",act}"#,
            "')",
            "c=",
            "ng=",
            "ntr=",
            "npids=",
            "nact=",
            "nargs=",
            #"while IFS= read -r rl; do"#,
            "case $rl in",
            #"C\ *) c="${c}${rl#C }|" ;;"#,
            #"S\ *) ng="${ng:+${ng}${nl}}${rl#S }" ;;"#,
            #"N\ *) ntr="${ntr:+${ntr}${nl}}${rl#N }" ;;"#,
            #"R\ *) nargs="${nargs:+${nargs}${nl}}${rl#R }" ;;"#,
            #"P\ *) npids="${rl#P }" ;;"#,
            #"A\ 1) nact=1 ;;"#,
            "esac",
            "done <<EOF",
            "$r",
            "EOF",
            "lastRaw=$rows",
            "active=$nact",
            #"if [ -n "$f" ] || [ "$c" != "$o" ]; then"#,
            "changed=1",
            "structChanged=1",
            "o=$c",
            "shownRows=$rows",
            "g=$ng",
            "tracked=$ntr",
            "trackedPids=$npids",
            "needArgs=$nargs",
            "jt=0",
            "nt=0",
            #"elif [ "$jt" -ge 6 ]; then"#,
            "jt=0",
            #"if [ "$rows" != "$shownRows" ]; then"#,
            "changed=1",
            "shownRows=$rows",
            "g=$ng",
            "tracked=$ntr",
            "trackedPids=$npids",
            "needArgs=$nargs",
            "fi",
            "fi",
            #"elif [ "$jt" -ge 6 ]; then"#,
            "jt=0",
            #"if [ "$rows" != "$shownRows" ]; then"#,
            "changed=1",
            "shownRows=$rows",
            "fi",
            "fi",
            "names=$previousNames",
            #"if [ -n "$trackedPids" ]; then"#,
            #"if [ -n "$f" ] || [ -n "$structChanged" ] || [ "$nt" -ge 6 ]; then"#,
            "nt=0",
            #"psout=$(LC_ALL=C TZ=UTC ps -o pid=,tpgid=,lstart= -p "$trackedPids" 2>/dev/null </dev/null)"#,
            #"names=$({ printf '%s\n' "$psout"; echo =; printf '%s\n' "$tracked"; } | awk '!b{if($0=="="){b=1;next}if(NF>=3){T[$1]=$2;ls="";for(q=3;q<=NF;q++)ls=ls $q;gsub(/[^A-Za-z0-9]/,"",ls);L[$1]=ls}next}NF==6&&T[$2]==$3&&L[$3]==$4{print "N",$1,$5,$6}')"#,
            "fi",
            "else",
            "names=",
            "nt=0",
            "fi",
            #"if [ -n "$changed" ] || [ "$names" != "$previousNames" ]; then"#,
            #"printf '%s begin\n%s\n%s argv\n' "$n" "$shownRows" "$n" || return 0"#,
            #"if [ -n "$needArgs" ]; then printf '%s\n' "$needArgs" | a || return 0; fi"#,
            #"[ -z "$names" ] || printf '%s\n' "$names" || return 0"#,
            #"printf '%s end\n' "$n" || return 0"#,
            "previousNames=$names",
            "f=",
            "hb=0",
            "qt=0",
            "else",
            "qt=$((qt + 1))",
            #"if [ "$hb" -ge 5 ]; then"#,
            #"printf '%s alive\n' "$n" || return 0"#,
            "hb=0",
            "fi",
            "fi",
            #"if [ -n "$active" ]; then max_sl=2; else max_sl=4; fi"#,
            #"if [ "$qt" -ge 10 ]; then sl=$max_sl; elif [ "$qt" -ge 5 ]; then sl=2; else sl=1; fi"#,
            "hb=$((hb + sl))",
            "jt=$((jt + sl))",
            "nt=$((nt + sl))",
            #"sleep "$sl""#,
            "done",
            #"printf '%s gone\n' "$n""#,
            "}",
        ]
    }

    /// `a`: for each `pane pid` line, the arguments of the process leading the
    /// foreground process group of that pane's terminal, in hex with a NUL
    /// between two, as `A pane hex`. `A pane -` says they could not be read.
    /// Given an argument (`a 1`), each line ends with that leader's pid, or `-`
    /// when no live leader answered. Linux reads `/proc`. macOS asks `ps` for
    /// the group and `KERN_PROCARGS2` through perl for the arguments, as
    /// `HostProcessReader` does; where that gives nothing, as for a process
    /// that took a title, `ps` gives its words in one line, printed as
    /// `a pane hex`.
    fileprivate static var argumentReader: [String] {
        [
            "a() (",
            "w=${1:-}",
            "case $k in",
            "Linux)",
            "while read -r q p; do",
            "x=-",
            "g=-",
            "l=",
            #"{ read -r l <"/proc/$p/stat"; } 2>/dev/null"#,
            // The foreground group is the sixth field past the last `) `, which
            // ends the command name whatever the name holds.
            #"l=${l##*") "}"#,
            "set -- $l",
            "case ${6:-} in",
            "''|0|*[!0-9]*) ;;",
            "*)",
            #"if [ -r "/proc/$6/stat" ]; then"#,
            "g=$6",
            #"h=$(head -c \#(argumentBytes) "/proc/$6/cmdline" 2>/dev/null | od -An -v -tx1 | tr -d ' \n')"#,
            #"[ -z "$h" ] || x=$h"#,
            "fi",
            ";;",
            "esac",
            #"if [ -n "$w" ]; then printf 'A %s %s %s\n' "$q" "$x" "$g" || exit 1; else printf 'A %s %s\n' "$q" "$x" || exit 1; fi"#,
            "done",
            ";;",
            "Darwin)",
            "r=$(cat)",
            #"[ -n "$r" ] || exit 0"#,
            #"l=$(printf '%s\n' "$r" | awk '{printf "%s%s",(NR>1?",":""),$2}')"#,
            #"m=$(/bin/ps -o pid=,tpgid= -p "$l" 2>/dev/null </dev/null)"#,
            #"r=$({ printf '%s\n' "$m"; echo =; printf '%s\n' "$r"; } | awk '"#,
            #"!b{if($0=="=")b=1;else if(NF==2)G[$1]=$2;next}"#,
            #"{print $1,(G[$2]+0>0?G[$2]:"-")}"#,
            "')",
            #"if [ -x "$P" ]; then"#,
            #"printf '%s\n' "$r" | "$P" -e '"#,
            "use strict;",
            "my $w=shift @ARGV;",
            "my $b=\"\\0\"x1048576;",
            "while(my $l=<STDIN>){chomp $l;my($q,$g)=split(\" \",$l);next unless defined $g;my $x=\"-\";my $k=\"A\";",
            "if($g=~/\\A[0-9]+\\z/&&$g>0){",
            "my $m=pack(\"i3\",1,49,$g);my $n=pack(\"Q\",1048576);",
            "if(syscall(202,$m,3,$b,$n,0,0)==0){",
            "my $d=substr($b,0,unpack(\"Q\",$n));my $c=unpack(\"i\",$d);",
            "my $r=substr($d,4);$r=~s/^[^\\0]*\\0+//;my @a=split(/\\0/,$r,-1);",
            "if($c>=1&&$c<=@a){my $v=substr(join(\"\\0\",splice(@a,0,$c)),0,\(argumentBytes));"
                + "$x=unpack(\"H*\",$v) if length $v;}}",
            "if($x eq \"-\"){my $t=`/bin/ps -ww -o args= -p $g 2>/dev/null </dev/null`;",
            "if($?!=0){$g=\"-\";}else{chomp $t;$t=substr($t,0,\(argumentBytes));"
                + "if(length $t){$x=unpack(\"H*\",$t);$k=\"a\";}}}}else{$g=\"-\";}",
            "print($w ? \"$k $q $x $g\\n\" : \"$k $q $x\\n\") or exit 1;}",
            #"' -- "$w" || exit 1"#,
            "else",
            #"printf '%s\n' "$r" | while read -r q p; do"#,
            "h=",
            "case $p in",
            "-) ;;",
            "*)",
            #"if o=$(/bin/ps -ww -o args= -p "$p" 2>/dev/null </dev/null); then"#,
            #"h=$(printf '%s\n' "$o" | head -c \#(argumentBytes) | od -An -v -tx1 | tr -d ' \n')"#,
            "else",
            "p=-",
            "fi",
            ";;",
            "esac",
            "h=${h%0a}",
            #"if [ -n "$h" ]; then k=a; x=$h; else k=A; x=-; fi"#,
            #"if [ -n "$w" ]; then printf '%s %s %s %s\n' "$k" "$q" "$x" "$p" || exit 1; else printf '%s %s %s\n' "$k" "$q" "$x" || exit 1; fi"#,
            "done || exit 1",
            "fi",
            ";;",
            "*)",
            #"while read -r q p; do if [ -n "$w" ]; then printf 'A %s - -\n' "$q" || exit 1; else printf 'A %s -\n' "$q" || exit 1; fi; done"#,
            ";;",
            "esac",
            ")",
        ]
    }

    fileprivate static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Reading

    /// Reads the loop's output as it arrives, in whatever pieces. It keeps each
    /// pane's arguments between snapshots, since the loop prints them only when
    /// they may have changed, and forgets those of a pane no longer listed and
    /// of another server.
    ///
    /// Nothing a row holds can end a snapshot early or pass for another row: the
    /// first line holds only ids and numbers, and the text after it is taken by
    /// its length. A row that does not read as one is dropped alone.
    package struct Reader: Sendable {
        private enum State {
            case idle
            case rows
            case arguments
        }

        private let begin: Data
        private let argumentsMark: Data
        private let end: Data
        private let alive: Data
        private let gone: Data
        private let headerPrefix: Data
        package private(set) var header = Header()
        private var buffer = Data()
        private var bufferHead = 0
        private var state = State.idle
        private var pending = TmuxInventory()
        private var pendingArguments: [String: [String]?] = [:]
        private var names: [String: (program: String, name: String)] = [:]
        private var instance: TmuxServerInstance?
        private var argumentsByPane: [String: [String]] = [:]

        package init(nonce: String) {
            begin = Data("\(nonce) begin".utf8)
            argumentsMark = Data("\(nonce) argv".utf8)
            end = Data("\(nonce) end".utf8)
            alive = Data("\(nonce) alive".utf8)
            gone = Data("\(nonce) gone".utf8)
            headerPrefix = Data("\(nonce) header ".utf8)
        }

        package mutating func read(_ bytes: Data) -> [Event] {
            if !bytes.isEmpty {
                buffer.append(bytes)
            }
            var events: [Event] = []
            let base = buffer.startIndex
            var offset = base + bufferHead
            let bufferEnd = buffer.endIndex
            while offset < bufferEnd, let newline = buffer[offset..<bufferEnd].firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[offset..<newline]
                let next = newline + 1
                if line == begin {
                    state = .rows
                    pending = TmuxInventory()
                    pendingArguments = [:]
                    names = [:]
                    offset = next
                    continue
                }
                switch state {
                case .idle:
                    if line == alive {
                        events.append(.alive)
                    } else if line == gone {
                        events.append(.gone)
                    } else if line.starts(with: headerPrefix) {
                        noteHeader(line[(line.startIndex + headerPrefix.count)...])
                    }
                    offset = next
                case .rows:
                    if line == argumentsMark {
                        state = .arguments
                        offset = next
                        continue
                    }
                    guard let row = Row(line: line) else {
                        offset = next
                        continue
                    }
                    switch TmuxQuotedField.readRecord(
                        from: buffer, at: next, count: TmuxInventoryLoop.textFieldCount,
                        limit: TmuxInventoryLoop.rowTextLimit,
                        rejectedLines: [begin, argumentsMark, end, alive, gone])
                    {
                    case .complete(let fields, let rowEnd):
                        append(row, fields: fields)
                        offset = rowEnd
                    case .incomplete:
                        compactBuffer(to: offset)
                        return events
                    case .invalid:
                        offset = next
                    }
                case .arguments:
                    if line == end {
                        state = .idle
                        events.append(.inventory(finish()))
                    } else {
                        noteArguments(line)
                    }
                    offset = next
                }
            }
            compactBuffer(to: offset)
            return events
        }

        private mutating func compactBuffer(to offset: Int) {
            let base = buffer.startIndex
            bufferHead = offset - base
            if bufferHead >= buffer.count {
                buffer.removeAll(keepingCapacity: true)
                bufferHead = 0
            } else if bufferHead >= 65536, bufferHead * 2 >= buffer.count {
                buffer.removeSubrange(base..<(base + bufferHead))
                bufferHead = 0
            }
        }

        private mutating func noteHeader(_ slice: Data.SubSequence) {
            let text = String(decoding: slice, as: UTF8.self)
            func value(_ key: String) -> String? {
                guard text.hasPrefix(key + " ") else { return nil }
                let value = String(text.dropFirst(key.count + 1))
                return value.isEmpty ? nil : value
            }
            if let kernel = value("kernel") {
                header.kernel = kernel
            } else if let shell = value("shell") {
                header.shell = shell
            } else if let versionLine = value("version") {
                header.versionLine = versionLine
            }
        }

        private mutating func append(_ row: Row, fields: [String]) {
            // One answer comes from one server.
            if pending.instance == nil { pending.instance = row.instance }
            guard pending.instance == row.instance else { return }
            pending.panes.append(row.pane(fields: fields))
        }

        /// `A %1 6869006f` holds the arguments with a NUL between two, `a %1 …`
        /// the words of a process's title in one line, and `A %1 -` nothing.
        private mutating func noteArguments(_ line: Data) {
            if line.first == UInt8(ascii: "N") {
                let fields = String(decoding: line, as: UTF8.self).split(separator: " ")
                if fields.count == 4, fields[0] == "N" {
                    names[String(fields[1])] = (String(fields[2]), String(fields[3]))
                }
                return
            }
            guard let parsed = parseArguments(line, withProcessID: false) else { return }
            pendingArguments[parsed.pane] = .some(parsed.arguments)
        }

        private mutating func finish() -> TmuxInventory {
            if pending.instance != instance {
                instance = pending.instance
                argumentsByPane = [:]
            }
            let listed = Set(pending.panes.map(\.paneID))
            argumentsByPane = argumentsByPane.filter { listed.contains($0.key) }
            for (pane, arguments) in pendingArguments where listed.contains(pane) {
                argumentsByPane[pane] = arguments
            }
            for index in pending.panes.indices where !pending.panes[index].isDead {
                pending.panes[index].foregroundArguments = argumentsByPane[pending.panes[index].paneID]
                let name = names[pending.panes[index].paneID]
                pending.panes[index].namedProgram = name?.program
                pending.panes[index].managementName = name?.name
            }
            let inventory = pending
            pending = TmuxInventory()
            pendingArguments = [:]
            return inventory
        }

        private static func bytes(hex: Data.SubSequence) -> Data? {
            TmuxInventoryLoop.bytes(hex: hex)
        }
    }

    fileprivate static func parseArguments(
        _ line: Data.SubSequence, withProcessID: Bool
    ) -> (pane: String, arguments: [String]?, pid: Int?)? {
        let words = line.split(separator: UInt8(ascii: " "), omittingEmptySubsequences: false)
        guard words.count == (withProcessID ? 4 : 3), words[0].count == 1, let kind = words[0].first,
            kind == UInt8(ascii: "A") || kind == UInt8(ascii: "a"),
            let pane = Row.id(words[1], sigil: "%")
        else { return nil }
        let pid: Int?
        if withProcessID {
            if words[3] == Data("-".utf8) {
                pid = nil
            } else if let parsed = Row.positiveNumber(words[3]) {
                pid = parsed
            } else {
                return nil
            }
        } else {
            pid = nil
        }
        guard let bytes = bytes(hex: words[2]) else {
            return (pane, nil, pid)
        }
        let separator: UInt8 = kind == UInt8(ascii: "A") ? 0 : UInt8(ascii: " ")
        var arguments = bytes.split(separator: separator, omittingEmptySubsequences: kind != UInt8(ascii: "A"))
            .map { String(decoding: $0, as: UTF8.self) }
        // What Linux keeps of an argument list ends in a NUL.
        if bytes.last == 0, arguments.last == "" { arguments.removeLast() }
        return (pane, arguments.isEmpty ? nil : arguments, pid)
    }

    private static func bytes(hex: Data.SubSequence) -> Data? {
        guard !hex.isEmpty, hex.count % 2 == 0 else { return nil }
        var bytes = Data(capacity: hex.count / 2)
        var high: UInt8?
        for digit in hex {
            let value: UInt8
            switch digit {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = digit - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): value = digit - UInt8(ascii: "a") + 10
            default: return nil
            }
            if let first = high {
                bytes.append(first << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return bytes
    }

    package static func isPaneID(_ value: String) -> Bool {
        Row.id(Data(value.utf8)[...], sigil: "%") == value
    }

    /// A row's first line.
    fileprivate struct Row {
        let instance: TmuxServerInstance
        let sessionID: String
        let windowID: String
        let windowIndex: Int
        let paneID: String
        let paneIndex: Int
        let processID: Int
        let width: Int
        let height: Int
        let isDead: Bool
        let hasPipe: Bool
        let windowRenamesAutomatically: Bool

        init?(line: Data.SubSequence) {
            let fields = line.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false)
            guard fields.count == fixedFieldCount else { return nil }
            func number(_ index: Int) -> Int? {
                let field = fields[index]
                guard !field.isEmpty, field.count <= 18,
                    field.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
                else { return nil }
                return Int(String(decoding: field, as: UTF8.self))
            }
            guard let pid = number(0), let startTime = number(1), let sessionID = Self.id(fields[2], sigil: "$"),
                let windowID = Self.id(fields[3], sigil: "@"), let windowIndex = number(4),
                let paneID = Self.id(fields[5], sigil: "%"), let paneIndex = number(6),
                let width = number(8), let height = number(9), let dead = number(10), let pipe = number(11),
                let automaticRename = number(12),
                // tmux 3.8 prints no `pane_pid` once a pane's terminal has closed,
                // where earlier releases keep the one its process had.
                let processID = number(7) ?? (fields[7].isEmpty ? 0 : nil)
            else { return nil }
            instance = TmuxServerInstance(pid: pid, startTime: startTime)
            self.sessionID = sessionID
            self.windowID = windowID
            self.windowIndex = windowIndex
            self.paneID = paneID
            self.paneIndex = paneIndex
            self.processID = processID
            self.width = width
            self.height = height
            isDead = dead != 0
            hasPipe = pipe != 0
            windowRenamesAutomatically = automaticRename != 0
        }

        func pane(fields: [String]) -> TmuxInventory.Pane {
            TmuxInventory.Pane(
                sessionID: sessionID, sessionName: fields[0], windowID: windowID,
                windowIndex: windowIndex, windowName: fields[1],
                windowRenamesAutomatically: windowRenamesAutomatically, paneID: paneID,
                paneIndex: paneIndex, processID: processID, command: fields[2], path: fields[3],
                width: width, height: height, isDead: isDead, hasPipe: hasPipe,
                status: fields[4], agentSession: fields[5], pipeMark: fields[6], attachMark: fields[7],
                worktree: fields[8], chatPick: fields[9], helperLead: fields[11], title: fields[12])
        }

        static func positiveNumber(_ field: Data.SubSequence) -> Int? {
            guard !field.isEmpty, field.count <= 18,
                field.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                let value = Int(String(decoding: field, as: UTF8.self)), value > 0
            else { return nil }
            return value
        }

        static func wholeNumber(_ field: Data.SubSequence) -> Int? {
            guard !field.isEmpty, field.count <= 18,
                field.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
            else { return nil }
            return Int(String(decoding: field, as: UTF8.self))
        }

        /// `$3`, `@12` or `%7`: tmux's sigil and a number.
        static func id(_ field: Data.SubSequence, sigil: Character) -> String? {
            guard field.count > 1, field.count <= 19, field.first == sigil.asciiValue,
                field.dropFirst().allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
            else { return nil }
            return String(decoding: field, as: UTF8.self)
        }
    }
}

/// What a one-shot foreground look finds for one tmux Pane (ADR 0045), sharing
/// `TmuxInventoryLoop`'s row format and foreground process-group reader.
package enum TmuxPaneForeground: Equatable, Sendable {
    package struct Sample: Equatable, Sendable {
        package var instance: TmuxServerInstance
        package var pane: TmuxInventory.Pane
        /// The leader of the Pane's foreground process group (`tpgid`), nil
        /// when the Host could not name a live leader.
        package var foregroundPID: Int?

        package init(instance: TmuxServerInstance, pane: TmuxInventory.Pane, foregroundPID: Int? = nil) {
            self.instance = instance
            self.pane = pane
            self.foregroundPID = foregroundPID
        }
    }

    case serverNotRunning
    case paneGone(instance: TmuxServerInstance)
    case dead(instance: TmuxServerInstance)
    case live(Sample)

    package static func script(executable: String, socket: String, pane: String, nonce: String) -> String? {
        guard TmuxInventoryLoop.Row.id(Data(pane.utf8)[...], sigil: "%") == pane else { return nil }
        let argBytes = TmuxInventoryLoop.argumentBytes
        let lines: [String] = [
            "LC_ALL=C",
            "export LC_ALL",
            "set -f",
            "t=\(TmuxInventoryLoop.quoted(executable))",
            "s=\(TmuxInventoryLoop.quoted(socket))",
            "n=\(TmuxInventoryLoop.quoted(nonce))",
            "q=\(TmuxInventoryLoop.quoted(pane))",
            "F=\(TmuxInventoryLoop.quoted(TmuxInventoryLoop.format))",
            "P=/usr/bin/perl",
            "k=$(uname -s 2>/dev/null)",
            ##"out=$("$t" -N -u -S "$s" display-message -p '#{pid} #{start_time}' \; list-panes -a -f "#{==:#{pane_id},$q}" -F "$F" 2>/dev/null </dev/null) || {"##,
            #"printf '%s gone\n' "$n""#,
            "exit 0",
            "}",
            "nl='\n'",
            "tab='\t'",
            #"i=${out%%"$nl"*}"#,
            #"if [ "$i" != "$out" ]; then c=${out#*"$nl"}; else c=; fi"#,
            "pid_live=",
            #"if [ -n "$c" ]; then"#,
            #"h=${c%%"$nl"*}"#,
            "x=$h",
            #"x=${x#*"$tab"}; x=${x#*"$tab"}; x=${x#*"$tab"}; x=${x#*"$tab"}; x=${x#*"$tab"}"#,
            #"f6=${x%%"$tab"*}; x=${x#*"$tab"}"#,
            #"x=${x#*"$tab"}"#,
            #"f8=${x%%"$tab"*}; x=${x#*"$tab"}"#,
            #"x=${x#*"$tab"}; x=${x#*"$tab"}"#,
            #"f11=${x%%"$tab"*}"#,
            "case $f8 in ''|*[!0-9]*) f8= ;; esac",
            #"if [ "$f6" = "$q" ] && [ "$f11" = 0 ] && [ -n "$f8" ]; then pid_live=$f8; fi"#,
            "fi",
            #"printf '%s server %s\n%s begin\n%s\n%s argv\n' "$n" "$i" "$n" "$c" "$n""#,
            #"if [ -n "$pid_live" ]; then"#,
            "case $k in",
            "Linux)",
            #"if [ -x "$P" ]; then"#,
            #""$P" -e 'use strict;my($q,$pp)=@ARGV;my($x,$g)=("-","-");if(open(my $sf,"<","/proc/$pp/stat")){local $/;my $st=<$sf>;close($sf);if(defined $st&&$st=~/\A.*\) (.*)\z/s){my @f=split(" ",$1);my $tg=$f[5]//"";if($tg=~/\A[1-9][0-9]*\z/&&-r "/proc/$tg/stat"){$g=$tg;if(open(my $cf,"<","/proc/$tg/cmdline")){my $cb="";read($cf,$cb,\#(argBytes));close($cf);$x=unpack("H*",$cb) if length $cb;}}}}print "A $q $x $g\n" or exit 1;' -- "$q" "$pid_live" 2>/dev/null </dev/null || exit 1"#,
            "else",
            "x=-; g=-; l=",
            #"{ read -r l <"/proc/$pid_live/stat"; } 2>/dev/null"#,
            #"l=${l##*") "}"#,
            "set -- $l",
            "case ${6:-} in",
            "''|0|*[!0-9]*) ;;",
            "*)",
            #"if [ -r "/proc/$6/stat" ]; then g=$6; h=$(head -c \#(argBytes) "/proc/$6/cmdline" 2>/dev/null | od -An -v -tx1 | tr -d ' \n'); [ -z "$h" ] || x=$h; fi"#,
            ";;",
            "esac",
            #"printf 'A %s %s %s\n' "$q" "$x" "$g" || exit 1"#,
            "fi",
            ";;",
            "Darwin)",
            #"if [ -x "$P" ]; then"#,
            #""$P" -e 'use strict;my($q,$pp)=@ARGV;my $g="-";if(open(my $ph,"-|","/bin/ps","-o","tpgid=","-p",$pp)){my $ln=<$ph>//"";close($ph);$ln=~s/\s+//g;$g=$ln if $ln=~/\A[0-9]+\z/&&$ln>0;}my($x,$ak)=("-","A");if($g ne "-"){my $b="\0"x1048576;my $m=pack("i3",1,49,$g);my $nl=pack("Q",1048576);if(syscall(202,$m,3,$b,$nl,0,0)==0){my $d=substr($b,0,unpack("Q",$nl));my $c=unpack("i",$d);my $rr=substr($d,4);$rr=~s/^[^\0]*\0+//;my @a=split(/\0/,$rr,-1);if($c>=1&&$c<=@a){my $v=substr(join("\0",splice(@a,0,$c)),0,\#(argBytes));$x=unpack("H*",$v) if length $v;}}if($x eq "-"){if(open(my $ah,"-|","/bin/ps","-ww","-o","args=","-p",$g)){local $/;my $at=<$ah>;close($ah);if($?!=0){$g="-";}elsif(defined $at){chomp $at;$at=substr($at,0,\#(argBytes));if(length $at){$x=unpack("H*",$at);$ak="a";}}else{$g="-";}}}}print "$ak $q $x $g\n" or exit 1;' -- "$q" "$pid_live" 2>/dev/null </dev/null || exit 1"#,
            "else",
            #"g=$(/bin/ps -o tpgid= -p "$pid_live" 2>/dev/null </dev/null)"#,
            "set -- $g; g=${1:-}",
            "case $g in ''|0|*[!0-9]*) g=- ;; esac",
            "h=",
            #"if [ "$g" != "-" ]; then"#,
            #"if o=$(/bin/ps -ww -o args= -p "$g" 2>/dev/null </dev/null); then h=$(printf '%s\n' "$o" | head -c \#(argBytes) | od -An -v -tx1 | tr -d ' \n'); else g=-; fi"#,
            "fi",
            "h=${h%0a}",
            #"if [ -n "$h" ]; then printf 'a %s %s %s\n' "$q" "$h" "$g" || exit 1; else printf 'A %s - %s\n' "$q" "$g" || exit 1; fi"#,
            "fi",
            ";;",
            "*)",
            #"printf 'A %s - -\n' "$q" || exit 1"#,
            ";;",
            "esac",
            "fi",
            #"printf '%s end\n' "$n""#,
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    package static func parse(stdout: Data, pane: String, nonce: String) -> Self? {
        guard TmuxInventoryLoop.Row.id(Data(pane.utf8)[...], sigil: "%") == pane else { return nil }
        let serverPrefix = Data("\(nonce) server ".utf8)
        let begin = Data("\(nonce) begin".utf8)
        let argumentsMark = Data("\(nonce) argv".utf8)
        let end = Data("\(nonce) end".utf8)
        let gone = Data("\(nonce) gone".utf8)

        enum State {
            case idle, rows, arguments
        }

        var state = State.idle
        var serverInstance: TmuxServerInstance?
        var foundRow: (instance: TmuxServerInstance, pane: TmuxInventory.Pane)?
        var foreground: (arguments: [String]?, pid: Int?)?
        var offset = stdout.startIndex

        while let newline = stdout[offset...].firstIndex(of: UInt8(ascii: "\n")) {
            let line = stdout[offset..<newline]
            let next = stdout.index(after: newline)
            switch state {
            case .idle:
                if line == gone { return .serverNotRunning }
                if line.starts(with: serverPrefix) {
                    let rest = line[(line.startIndex + serverPrefix.count)...]
                    let parts = rest.split(separator: UInt8(ascii: " "), omittingEmptySubsequences: false)
                    guard parts.count == 2,
                        let pid = TmuxInventoryLoop.Row.wholeNumber(parts[0]),
                        let startTime = TmuxInventoryLoop.Row.wholeNumber(parts[1])
                    else { return nil }
                    serverInstance = TmuxServerInstance(pid: pid, startTime: startTime)
                } else if line == begin, serverInstance != nil {
                    state = .rows
                }
                offset = next
            case .rows:
                if line == argumentsMark {
                    state = .arguments
                    offset = next
                    continue
                }
                guard let row = TmuxInventoryLoop.Row(line: line) else {
                    offset = next
                    continue
                }
                guard
                    case .complete(let fields, let rowEnd) = TmuxQuotedField.readRecord(
                        from: stdout, at: next, count: TmuxInventoryLoop.textFieldCount,
                        limit: TmuxInventoryLoop.rowTextLimit,
                        rejectedLines: [begin, argumentsMark, end, gone])
                else {
                    offset = next
                    continue
                }
                if foundRow == nil, row.paneID == pane {
                    foundRow = (row.instance, row.pane(fields: fields))
                }
                offset = rowEnd
            case .arguments:
                if line == end {
                    guard let serverInstance else { return nil }
                    guard var found = foundRow else { return .paneGone(instance: serverInstance) }
                    guard found.instance == serverInstance else { return nil }
                    if found.pane.isDead { return .dead(instance: serverInstance) }
                    found.pane.foregroundArguments = foreground?.arguments
                    return .live(
                        Sample(instance: serverInstance, pane: found.pane, foregroundPID: foreground?.pid))
                }
                if let parsed = TmuxInventoryLoop.parseArguments(line, withProcessID: true), parsed.pane == pane {
                    foreground = (parsed.arguments, parsed.pid)
                }
                offset = next
            }
        }
        return nil
    }
}

/// Decodes `#{q:...}` format fields printed by tmux 3.3 and later across both
/// raw UTF-8 releases (3.3a, 3.6+) and `strvis` releases (3.4, 3.5a). tmux 3.8
/// also escapes `{`, `}`, a tab and a newline, which every earlier release
/// prints bare, so both forms are read.
package enum TmuxQuotedField {
    package enum RecordResult: Equatable, Sendable {
        case complete([String], nextOffset: Int)
        case incomplete
        case invalid
    }

    private static let shellQuotedNonSpace: Set<UInt8> = Set("|&;<>()$`\"'*?[#=%".utf8)
    private static let shellQuotedEscaped: Set<UInt8> = Set("|&;<>(){}`\"'*?[# =%\n\t".utf8)

    private static func cEscapeByte(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "a"): 0x07
        case UInt8(ascii: "b"): 0x08
        case UInt8(ascii: "f"): 0x0c
        case UInt8(ascii: "r"): 0x0d
        case UInt8(ascii: "v"): 0x0b
        default: nil
        }
    }

    private static func isOctalDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "7")
    }

    private static func isRejectedLine(in buffer: Data, at lineStart: Int, rejectedLines: [Data]) -> Bool {
        guard !rejectedLines.isEmpty, lineStart < buffer.endIndex,
            let newline = buffer[lineStart...].firstIndex(of: UInt8(ascii: "\n"))
        else { return false }
        let slice = buffer[lineStart..<newline]
        return rejectedLines.contains { $0 == slice }
    }

    /// Reads `count` space-terminated `#{q:...}` fields followed by `.\n` starting
    /// at `startOffset` in `buffer`.
    package static func readRecord(
        from buffer: Data,
        at startOffset: Int,
        count: Int,
        limit: Int = 1 << 20,
        rejectedLines: [Data] = []
    ) -> RecordResult {
        let end = buffer.endIndex
        if isRejectedLine(in: buffer, at: startOffset, rejectedLines: rejectedLines) {
            return .invalid
        }
        var cursor = startOffset
        var values: [String] = []
        values.reserveCapacity(count)

        for _ in 0..<count {
            var bytes = Data()
            var closed = false

            while cursor < end {
                if cursor - startOffset > limit { return .invalid }
                var slashes = 0
                while cursor < end, buffer[cursor] == UInt8(ascii: "\\") {
                    slashes += 1
                    cursor += 1
                    if cursor - startOffset > limit { return .invalid }
                }
                if cursor >= end { return .incomplete }
                let byte = buffer[cursor]

                if slashes == 0 {
                    if byte == UInt8(ascii: " ") {
                        cursor += 1
                        closed = true
                        break
                    }
                    if shellQuotedNonSpace.contains(byte) { return .invalid }
                    bytes.append(byte)
                    cursor += 1
                    if byte == UInt8(ascii: "\n"),
                        isRejectedLine(in: buffer, at: cursor, rejectedLines: rejectedLines)
                    {
                        return .invalid
                    }
                    continue
                }

                if byte == UInt8(ascii: "$") {
                    let rawSlashes = (slashes - 1) / 2
                    if rawSlashes > 0 {
                        bytes.append(contentsOf: repeatElement(UInt8(ascii: "\\"), count: rawSlashes))
                    }
                    bytes.append(UInt8(ascii: "$"))
                    cursor += 1
                    continue
                }

                let half = slashes / 2
                if half > 0 {
                    bytes.append(contentsOf: repeatElement(UInt8(ascii: "\\"), count: half))
                }
                if slashes % 2 == 0 { continue }

                if shellQuotedEscaped.contains(byte) {
                    bytes.append(byte)
                    cursor += 1
                    if byte == UInt8(ascii: "\n"),
                        isRejectedLine(in: buffer, at: cursor, rejectedLines: rejectedLines)
                    {
                        return .invalid
                    }
                    continue
                }

                if let escaped = cEscapeByte(byte) {
                    bytes.append(escaped)
                    cursor += 1
                    continue
                }

                if isOctalDigit(byte) {
                    if cursor + 2 >= end {
                        if cursor + 1 < end, !isOctalDigit(buffer[cursor + 1]) { return .invalid }
                        return .incomplete
                    }
                    let d1 = buffer[cursor + 1]
                    let d2 = buffer[cursor + 2]
                    guard isOctalDigit(d1), isOctalDigit(d2) else { return .invalid }
                    let octalValue =
                        Int(byte - UInt8(ascii: "0")) * 64
                        + Int(d1 - UInt8(ascii: "0")) * 8
                        + Int(d2 - UInt8(ascii: "0"))
                    guard octalValue <= 0xff else { return .invalid }
                    bytes.append(UInt8(octalValue))
                    cursor += 3
                    continue
                }

                return .invalid
            }

            if !closed { return .incomplete }
            values.append(String(decoding: bytes, as: UTF8.self))
        }

        if cursor >= end { return .incomplete }
        guard buffer[cursor] == UInt8(ascii: ".") else { return .invalid }
        if cursor + 1 >= end { return .incomplete }
        guard buffer[cursor + 1] == UInt8(ascii: "\n") else { return .invalid }
        return .complete(values, nextOffset: cursor + 2)
    }

    /// Decodes a complete `display-message -p` output ending in `.\n` into `count` values.
    package static func decodeLine(_ data: Data, count: Int) -> [String]? {
        guard case .complete(let values, let nextOffset) = readRecord(from: data, at: data.startIndex, count: count),
            nextOffset == data.endIndex
        else { return nil }
        return values
    }
}
