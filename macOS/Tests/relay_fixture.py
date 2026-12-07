"""Disposable SYNTHETIC relay; no board, home-service or real telemetry access."""
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location("relay", pathlib.Path(__file__).parent / "ReferenceRelay.py")
module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
store = module.Store(":memory:")
server = module.Relay(("127.0.0.1", 0), store, "synthetic-client-only", "synthetic-device-only")
pathlib.Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
