-- OMP, XDFly and ZTW share one page.
local page = assert(_G.rfsuite.loadForVisit("app/pages/setup/esc_motors/esc_tools/escmfg/omp_xdfly_ztw.lua"))
return page({ id = "xdfly", name = "XDFly", model = "XDFLY" })
