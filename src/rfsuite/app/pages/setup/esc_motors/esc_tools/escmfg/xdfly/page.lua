-- OMP, XDFly and ZTW share one page.
local page = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/escmfg/omp_xdfly_ztw.lua", "t")()
return page({ id = "xdfly", name = "XDFly", model = "XDFLY" })
