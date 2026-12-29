import AppKit
import NovrinUI
import RecallCore
import SwiftUI

// Before everything else: the locked helper is this same program
if CommandLine.arguments.dropFirst().first == Reader.word { Reader.serve() }
