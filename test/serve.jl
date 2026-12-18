# serve.jl — `Helix.serve()` (LAUNCH v4 chunk 5; src/Serve.jl).
#
# The pieces that need no server, then one start from end to end: a second
# Julia process calls `Helix.serve(browser = false)` with a website of one
# page, the page and the server's health answer are fetched, the process is
# interrupted as Ctrl+C interrupts it, and the test checks that it printed its
# last line, printed no error, and left no server answering. The install tests
# of CI repeat this on Linux, macOS and Windows with the real website.
using Test
import Helix, HTTP, Sockets

@testset "Helix.serve()" begin
    @testset "the port" begin
        s = Sockets.listen(Sockets.ip"127.0.0.1", 0)       # a port the system chose
        taken = Int(Sockets.getsockname(s)[2])
        try
            @test !Helix._port_free(taken)
            p = Helix._free_port(taken)
            @test p !== nothing && taken < p < taken + Helix._SERVE_PORTS
        finally
            close(s)
        end
        @test Helix._port_free(taken)
    end

    @testset "the website's folder" begin
        dir = mktempdir()
        withenv("HELIX_SITE_DIR" => dir) do
            # An empty folder is not a website: the checkout's own, or none.
            @test Helix.Server.site_dir() != normpath(dir)
        end
        write(joinpath(dir, "index.html"), "<html>Helix test page</html>")
        withenv("HELIX_SITE_DIR" => dir) do
            @test Helix.Server.site_dir() == normpath(dir)
        end
    end

    @testset "a part of a file (the clips of the website)" begin
        br = Helix.Server.byte_range
        @test br("", 10) === nothing
        @test br("lines=1-2", 10) === nothing
        @test br("bytes=2-5", 10) == (2, 5)
        @test br("bytes=7-", 10) == (7, 9)
        @test br("bytes=-3", 10) == (7, 9)
        @test br("bytes=4-99", 10) == (4, 9)
        @test br("bytes=10-", 10) === false
        @test br("bytes=-0", 10) === false
    end

    @test !(:serve in names(Helix))        # `Helix.serve()`, not exported (Vasudeva, 2026-12-07)

    @testset "start, fetch, interrupt" begin
        site = mktempdir()
        write(joinpath(site, "index.html"), "<html>Helix test page</html>")
        s = Sockets.listen(Sockets.ip"127.0.0.1", 0)
        port = Int(Sockets.getsockname(s)[2]); close(s)
        out = joinpath(mktempdir(), "serve.out")
        code = "using Helix; Helix.serve(browser = false, port = $port); println(\"returned\")"
        cmd = addenv(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`,
                     "HELIX_SITE_DIR" => site, "HELIX_PREWARM" => "0",
                     "JULIA_LOAD_PATH" => join(Base.load_path(), Sys.iswindows() ? ';' : ':'))
        proc = run(pipeline(cmd; stdout = out, stderr = out); wait = false)
        url = "http://127.0.0.1:$port"
        try
            t0 = time()
            while process_running(proc) && !occursin("Helix is running at $url", read(out, String)) &&
                  time() - t0 < 600
                sleep(1)
            end
            @test occursin("Helix is running at $url", read(out, String))
            r = HTTP.get(url; status_exception = false, retry = false)
            @test r.status == 200 && occursin("Helix test page", String(r.body))
            h = String(HTTP.get("$url/api/health"; status_exception = false, retry = false).body)
            @test occursin("\"mode\":\"local\"", h)
            if Sys.iswindows()
                kill(proc)                 # no Ctrl+C to send from here; CI's install test covers the stop
                wait(proc)
            else
                kill(proc, Base.SIGINT)
                wait(proc)
                text = read(out, String)
                @test occursin("Helix stopped.", text) && occursin("returned", text)
                @test !occursin("ERROR", text) && !occursin("fatal", text) && !occursin("signal", text)
            end
            # The server went with the process that started it.
            gone = false
            for _ in 1:40
                gone = try
                    HTTP.get("$url/api/health"; retry = false, connect_timeout = 2, readtimeout = 2); false
                catch
                    true
                end
                gone && break
                sleep(0.5)
            end
            @test gone
        finally
            process_running(proc) && kill(proc)
        end
    end
end
