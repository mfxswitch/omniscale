// The converter runs only the app's scripts, with a private Python search path.
#import <Foundation/Foundation.h>
#include <Python.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        NSString *helpers = [NSProcessInfo.processInfo.arguments.firstObject stringByDeletingLastPathComponent];
        NSString *contents = helpers.stringByDeletingLastPathComponent;
        NSString *root = [contents stringByAppendingPathComponent:@"Resources/ANR"];
        setenv("PATH", helpers.fileSystemRepresentation, 1);
        PyConfig config;
        PyConfig_InitIsolatedConfig(&config);
        config.site_import = 0;
        config.write_bytecode = 0;
        config.parse_argv = 0;
        config.module_search_paths_set = 1;
        PyStatus status = PyConfig_SetBytesArgv(&config, argc, argv);
        if (PyStatus_Exception(status)) Py_ExitStatusException(status);
        for (NSString *path in @[[root stringByAppendingPathComponent:@"stdlib.zip"],
                                 [contents stringByAppendingPathComponent:@"Frameworks"], root]) {
            wchar_t *value = Py_DecodeLocale(path.fileSystemRepresentation, NULL);
            if (!value) return 1;
            status = PyWideStringList_Append(&config.module_search_paths, value);
            PyMem_RawFree(value);
            if (PyStatus_Exception(status)) Py_ExitStatusException(status);
        }
        status = Py_InitializeFromConfig(&config);
        PyConfig_Clear(&config);
        if (PyStatus_Exception(status)) Py_ExitStatusException(status);
        int result = PyRun_SimpleString("import prepare, sys\n"
            "prepare.prepare_v20(sys.argv[1], sys.argv[2], source_only=True, metalfx=True)");
        return Py_FinalizeEx() < 0 || result != 0;
    }
}
