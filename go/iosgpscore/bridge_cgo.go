package main

/*
#include <stdlib.h>
*/
import "C"
import (
	"encoding/json"
	"unsafe"
)

func marshalToC(v any) *C.char {
	b, err := json.Marshal(v)
	if err != nil {
		return C.CString(`{"ok":false,"code":"JSON_ERROR","message":"marshal failed"}`)
	}
	return C.CString(string(b))
}

//export IosGps_Init
func IosGps_Init(ddiDir *C.char) *C.char {
	resp := globalEngine.Init(C.GoString(ddiDir))
	return marshalToC(resp)
}

//export IosGps_LoadPairingFile
func IosGps_LoadPairingFile(data unsafe.Pointer, length C.int, filename *C.char) *C.char {
	if data == nil || length <= 0 {
		return marshalToC(EngineResponse{OK: false, Code: "INVALID_PAIRING", Message: "Empty pairing data"})
	}
	bytes := C.GoBytes(data, length)
	resp := globalEngine.LoadPairing(bytes, C.GoString(filename))
	return marshalToC(resp)
}

//export IosGps_Connect
func IosGps_Connect(targetIP *C.char, autoMountDDI C.int) *C.char {
	resp := globalEngine.Connect(C.GoString(targetIP), autoMountDDI != 0)
	return marshalToC(resp)
}

//export IosGps_SetLocation
func IosGps_SetLocation(lat C.double, lon C.double) *C.char {
	resp := globalEngine.SetLocation(float64(lat), float64(lon))
	return marshalToC(resp)
}

//export IosGps_ClearLocation
func IosGps_ClearLocation() *C.char {
	resp := globalEngine.ClearLocation()
	return marshalToC(resp)
}

//export IosGps_Disconnect
func IosGps_Disconnect() *C.char {
	resp := globalEngine.Disconnect()
	return marshalToC(resp)
}

//export IosGps_GetLogs
func IosGps_GetLogs() *C.char {
	return marshalToC(globalEngine.GetLogs())
}

//export IosGps_ClearLogs
func IosGps_ClearLogs() {
	globalEngine.ClearLogs()
}

//export IosGps_FreeString
func IosGps_FreeString(ptr *C.char) {
	if ptr != nil {
		C.free(unsafe.Pointer(ptr))
	}
}

func main() {}
