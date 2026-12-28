// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "CryoRequest",
    platforms: [.macOS(.v14),
                .iOS(.v17),
                .tvOS(.v17),
                .watchOS(.v10)],
    products: [
        .library(
            name: "CryoRequest",
            targets: ["CryoRequest"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/snoux/CryoUtility.git", from: "3.0.0"),
        .package(url: "https://github.com/Alamofire/Alamofire.git", from: "5.10.2"),
        .package(url: "https://github.com/SwiftyJSON/SwiftyJSON.git", from: "5.0.2")
    ],
    targets: [
        .target(
            name: "CryoRequest",
            dependencies: ["Alamofire", "SwiftyJSON", .product(name: "CryoCore", package: "CryoUtility")]
        ),
        .testTarget(
            name: "CryoRequestTests",
            dependencies: ["CryoRequest"]),
    ]
)

