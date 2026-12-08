import Foundation
import HeelerCore

package enum ConsoleSelection: Hashable {
    case agent(ConsoleAgent.ID)
    case terminal(ConsoleTerminal.ID)
    indirect case leftBehind(ConsoleSelection)
}

