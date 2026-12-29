#pragma once

#include "../vendor/mz.h"
#include "../vendor/mz_os.h"
#include "../vendor/mz_strm_os.h"
#include "../vendor/mz_zip.h"

// Expose the compound C macro as a typed Swift constant.
static const uint16_t MinizipVersionMadeBy = MZ_VERSION_MADEBY;
