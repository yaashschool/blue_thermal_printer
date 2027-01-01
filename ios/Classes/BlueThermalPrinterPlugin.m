#import "BlueThermalPrinterPlugin.h"
#if __has_include(<blue_thermal_printer/blue_thermal_printer-Swift.h>)
#import <blue_thermal_printer/blue_thermal_printer-Swift.h>
#else
#import "blue_thermal_printer-Swift.h"
#endif

@implementation BlueThermalPrinterPlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  [SwiftBlueThermalPrinterPlugin registerWithRegistrar:registrar];
}
@end
