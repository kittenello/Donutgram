load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "DGPluginHost",
    module_name = "DGPluginHost",
    srcs = glob(["Sources/**/*.swift"]),
    deps = [
        "//Donutgram/DGPluginModel",
        "//Donutgram/DGPluginInstaller",
        "//Donutgram/DGPluginRuntime",
        "//Donutgram/DGPluginNetwork",
    ],
    visibility = ["//visibility:public"],
)
