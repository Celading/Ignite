package ignite.tests

import ignite.*
import std.collection.ArrayList

@Test
public class RouterHttpSemanticsTestSuite {
    @TestCase
    public func testSplitUnicodeParameterAndCatchAllPreserveSegments(): Unit {
        let router = Router(Config())
        let handlers = ArrayList<Handler>()
        handlers.add({ ctx => ctx.sendString("ok") })
        router.addRoute("GET", "/用户/:name/资料", handlers)
        router.addRoute("GET", "/文件/*", handlers)
        let parameter = router.matchRoute("GET", "//用户///🙂é//资料/")
        @Assert(parameter.matched, true)
        @Assert(parameter.params.get("name") ?? "missing", "🙂é")
        let catchAll = router.matchRoute("GET", "/文件/中文/🙂/é")
        @Assert(catchAll.matched, true)
        @Assert(catchAll.params.get("*") ?? "missing", "中文/🙂/é")
        @Assert(router.matchRoute("GET", "/用户/资料").matched, false)
    }

    @TestCase
    public func testCanonicalUnicodePathKeepsNormalizationAndRemoval(): Unit {
        for (strict in [false, true]) {
            let router = Router(Config(strictRouting: strict))
            let handlers = ArrayList<Handler>()
            handlers.add({ ctx => ctx.sendString("ok") })
            router.addRoute("GET", "/用户/🙂/é", handlers)
            for (path in ["/用户/🙂/é", "用户/🙂/é", "//用户///🙂//é"]) {
                let result = router.matchRoute("GET", path)
                @Assert(result.matched, true)
                match (result.route) {
                    case Some(route) => @Assert(route.path, "/用户/🙂/é")
                    case None => throw Exception("expected normalized Unicode route")
                }
            }
            let mismatch = router.matchRoute("POST", "/用户/🙂/é")
            @Assert(mismatch.matched, false)
            @Assert(contains(mismatch.allowedMethods, "GET"), true)
            @Assert(router.removeRoute("GET", "//用户//🙂/é"), true)
            @Assert(router.matchRoute("GET", "/用户/🙂/é").matched, false)
        }
    }

    @TestCase
    public func testCanonicalTrailingSlashRespectsStrictRouting(): Unit {
        let handlers = ArrayList<Handler>()
        handlers.add({ ctx => ctx.sendString("ok") })
        let strict = Router(Config(strictRouting: true))
        strict.addRoute("GET", "/用户", handlers)
        strict.addRoute("GET", "/用户/", handlers)
        for (path in ["/用户", "/用户/"]) {
            let result = strict.matchRoute("GET", path)
            @Assert(result.matched, true)
            match (result.route) {
                case Some(route) => @Assert(route.path, path)
                case None => throw Exception("expected distinct strict route")
            }
        }
        let loose = Router(Config())
        loose.addRoute("GET", "/用户/", handlers)
        @Assert(loose.matchRoute("GET", "/用户").matched, true)
        @Assert(loose.matchRoute("GET", "/用户/").matched, true)
    }

    @TestCase
    public func testMethodMismatchReturnsAllowedMethods(): Unit {
        let router = Router(Config())
        let handlers = ArrayList<Handler>()
        handlers.add({ ctx => ctx.sendString("ok") })
        router.addRoute("GET", "/users/:id", handlers)
        router.addRoute("POST", "/users/:id", handlers)

        let result = router.matchRoute("PUT", "/users/42")
        @Assert(result.matched, false)
        @Assert(contains(result.allowedMethods, "GET"), true)
        @Assert(contains(result.allowedMethods, "POST"), true)
    }

    @TestCase
    public func testUnknownPathHasNoAllowedMethods(): Unit {
        let router = Router(Config())
        let handlers = ArrayList<Handler>()
        handlers.add({ ctx => ctx.sendString("ok") })
        router.addRoute("GET", "/health", handlers)

        let result = router.matchRoute("POST", "/unknown")
        @Assert(result.matched, false)
        @Assert(result.allowedMethods.size, 0)
    }

    @TestCase
    public func testValidationFailureKeeps404Semantics(): Unit {
        let router = Router(Config())
        let handlers = ArrayList<Handler>()
        handlers.add({ ctx => ctx.sendString("ok") })
        let option = RouteOption().withParamValidation("id", "int")
        router.addRoute("GET", "/orders/:id", handlers, option: option)

        let result = router.matchRoute("GET", "/orders/abc")
        @Assert(result.matched, false)
        @Assert(result.allowedMethods.size, 0)
    }

    @TestCase
    public func testCatchAllRouteAlsoMatchesRootPath(): Unit {
        let router = Router(Config())
        let handlers = ArrayList<Handler>()
        handlers.add({ ctx => ctx.sendString("ok") })
        router.addRoute("GET", "/*", handlers)

        let result = router.matchRoute("GET", "/")
        @Assert(result.matched, true)
        @Assert(result.params.get("*") ?? "missing", "")
        match (result.route) {
            case Some(route) => @Assert(route.path, "/*")
            case None => throw Exception("expected catch-all route for root path")
        }
    }

    @TestCase
    public func testExactRootStillWinsOverCatchAllRootMatch(): Unit {
        let router = Router(Config())
        let exactHandlers = ArrayList<Handler>()
        exactHandlers.add({ ctx => ctx.sendString("root") })
        let catchAllHandlers = ArrayList<Handler>()
        catchAllHandlers.add({ ctx => ctx.sendString("catch") })
        router.addRoute("GET", "/", exactHandlers)
        router.addRoute("GET", "/*", catchAllHandlers)

        let result = router.matchRoute("GET", "/")
        @Assert(result.matched, true)
        match (result.route) {
            case Some(route) => @Assert(route.path, "/")
            case None => throw Exception("expected exact root route")
        }
    }

    func contains(values: ArrayList<String>, target: String): Bool {
        for (v in values) {
            if (v == target) {
                return true
            }
        }
        false
    }
}
