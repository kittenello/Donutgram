load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "CurrencyConversion",
    module_name = "CurrencyConversion",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/SSignalKit/SwiftSignalKit",
        "//submodules/AsyncDisplayKit",
        "//submodules/Display",
        "//Donutgram/DGSimpleSettings:DGSimpleSettings",
    ],
    visibility = [
        "//visibility:public",
    ],
)
