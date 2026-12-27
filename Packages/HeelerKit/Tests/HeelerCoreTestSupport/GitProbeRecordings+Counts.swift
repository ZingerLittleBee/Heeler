import Foundation

/// Real changes-script output recorded with nonce F00D,
/// /bin/sh -s and Apple Git 2.54.0. Only the home became /home/dev.
/// The script options match GitProbe.changesScript; these are not hand-built.
/// The recording is from the #387 scout.
package extension GitProbeRecordings {
    /// A branch two commits ahead of and one behind its upstream, with a
    /// modified text file, a staged binary change and an untracked file.
    static let tracking = (
        stdout: Data(
        """

        __HEELER_GIT_F00D__ version begin
        git version 2.54.0 (Apple Git-157)

        __HEELER_GIT_F00D__ version rc=0

        __HEELER_GIT_F00D__ home begin
        /home/dev
        __HEELER_GIT_F00D__ home rc=0

        __HEELER_GIT_F00D__ discover begin
        /home/dev/src/tracking

        /home/dev/src/tracking/.git
        .git

        __HEELER_GIT_F00D__ discover rc=0

        __HEELER_GIT_F00D__ status begin
        # branch.oid 0be88ac75ec0816d97e198cf062acf0517673711\u{0}# branch.head main\u{0}# branch.upstream origin/main\u{0}# branch.ab +2 -1\u{0}1 .M N... 100644 100644 100644 f00c965d8307308469e537302baa73048488f162 f00c965d8307308469e537302baa73048488f162 app.txt\u{0}1 M. N... 100644 100644 100644 bdc955b7b2e610ad5a72302b139a2e6cb325519a 350ed01038bfaa2fda2722ada23a75bdd971bd68 logo.bin\u{0}? notes.txt\u{0}
        __HEELER_GIT_F00D__ status rc=0

        __HEELER_GIT_F00D__ numstat begin
        3\t1\tapp.txt\u{0}-\t-\tlogo.bin\u{0}
        __HEELER_GIT_F00D__ numstat rc=0

        __HEELER_GIT_F00D__ head begin
        1790580000 Local two

        __HEELER_GIT_F00D__ head rc=0

        __HEELER_GIT_F00D__ done

        """.utf8),
        stderr: Data(
        """

        __HEELER_GIT_F00D__ version begin

        __HEELER_GIT_F00D__ version end

        __HEELER_GIT_F00D__ home begin

        __HEELER_GIT_F00D__ home end

        __HEELER_GIT_F00D__ discover begin

        __HEELER_GIT_F00D__ discover end

        __HEELER_GIT_F00D__ status begin

        __HEELER_GIT_F00D__ status end

        __HEELER_GIT_F00D__ numstat begin

        __HEELER_GIT_F00D__ numstat end

        __HEELER_GIT_F00D__ head begin

        __HEELER_GIT_F00D__ head end

        """.utf8))
}
