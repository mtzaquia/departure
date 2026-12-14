//
//  Copyright (c) 2026 @mtzaquia
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import RouteDomainFixtures
import SwiftUI
import Testing

@testable import Departure

#if DEBUG
    @MainActor @Suite(.serialized) struct RouteMapTraceTests {


        @Test func largeAdoptedTreeUsesOneCompleteStandardOutputDumpWithoutBuildingViews() {
            var builds = 0
            let engine = RouterEngine(
                routes: RootRouteMap {
                    Branches {
                        for branch in 0..<600 {
                            Branch(branch) { Push(NumberedRoute.self) }
                        }
                    }
                } destinations: {
                    RouteDestination(NumberedRoute.self) { _, _ in
                        builds += 1
                        return EmptyView()
                    }
                })
            let event = DepartureLogEvent.mapAdopted(definitions: engine.root.definitions, ownerID: engine.id)
            let lines = event.renderedMessage.components(separatedBy: "\n")
            let dump = event.standardOutputDump

            #expect(lines.count == 1_203)
            #expect(event.renderedMessage.utf8.count > 32_768)
            #expect(dump == event.renderedMessage)
            #expect(dump?.hasSuffix("   └─ branch #600 (Int)\n      └─ push NumberedRoute → destination #1") == true)
            #expect(builds == 0)
        }

        @Test func otherEventsKeepMultilineContextInUnifiedLogging() {
            let event = DepartureLogEvent.routeLookupStarted(routeType: NumberedRoute.self, activePath: "root")
            #expect(event.renderedMessage.contains("\n"))
            #expect(event.standardOutputDump == nil)
        }

        @Test func treeIdentifiesMissingAndConflictingBindingsWithoutPrintingConfiguredIDs() {
            let first = RouteDestination(DomainOnlyRoute.self) { _, _ in EmptyView() }
            let second = RouteDestination(DomainOnlyRoute.self) { _, _ in EmptyView() }
            let child = RouteMap(id: "private-scope") {
                Sheet(DomainOnlyRoute.self)
            } destinations: {
                second
            }
            let engine = RouterEngine(
                routes: RootRouteMap(id: "private-root") {
                    Sheet(DomainOnlyRoute.self)
                    Push(HomeDetailRoute.self) { child }
                    Sheet(SettingsRoute.self)
                    Push(SettingsRoute.self)
                    Branches {
                        Branch("private-branch") { Push(NumberedRoute.self) }
                        Branch("private-branch") { Push(NumberedRoute.self) }
                    }
                } destinations: {
                    first
                    RouteDestination(HomeDetailRoute.self) { _, _ in EmptyView() }
                })
            let tree = engine.root.definitions.departureMapTrace
            #expect(tree.contains("sheet DomainOnlyRoute → [destination conflict]"))
            #expect(tree.contains("sheet SettingsRoute → [missing destination] [declaration conflict]"))
            #expect(tree.contains("push NumberedRoute → [missing destination]"))
            #expect(tree.contains("branch #1 (String) [branch conflict]"))
            #expect(!tree.contains("private-"))
        }

        @Test func sharedBuildersAndGlobalConflictsKeepTheirTraceLabels() {
            let engine = RouterEngine(routes: RootRouteMap {
                Push(HomeDetailRoute.self) { Sheet(SettingsRoute.self) }
                GlobalMap { Sheet(SettingsRoute.self) { Push(HomeDetailRoute.self) } }
            } destinations: {
                testDestination(HomeDetailRoute.self)
                testDestination(SettingsRoute.self)
            })
            #expect(engine.root.definitions.departureMapTrace == """
                root
                ├─ push HomeDetailRoute → destination #1
                │  └─ sheet SettingsRoute → [destination conflict]
                └─ global
                   └─ sheet SettingsRoute → [destination conflict]
                      └─ push HomeDetailRoute → destination #1
                """)
        }

        @Test func adoptionTraceRespectsLevelsAndRunsOnceForEachOwner() {
            let previous = Departure.debug
            defer { Departure.debug = previous }
            let engine = RouterEngine(routes: RootRouteMap {})
            Departure.debug = .off
            #expect(!engine.traceMapAdoption())
            Departure.debug = .normal
            #expect(!engine.traceMapAdoption())
            #expect(!engine.hasTracedMapAdoption)
            Departure.debug = .trace
            #expect(engine.traceMapAdoption())
            #expect(engine.hasTracedMapAdoption)
            #expect(!engine.traceMapAdoption())
            engine.configureMap(RootRouteMap {})
            #expect(!engine.traceMapAdoption())
            let other = RouterEngine(routes: RootRouteMap {})
            #expect(other.traceMapAdoption())
        }

        @Test func mapConstructionDoesNotTraceBeforeTheHostAppears() {
            let previous = Departure.debug
            defer { Departure.debug = previous }
            Departure.debug = .trace
            let owner = RootRouter()
            _ = WithRouter(routes: RootRouteMap {}, router: owner) { EmptyView() }
            #expect(!owner.engine.hasTracedMapAdoption)
        }
    }
#endif
