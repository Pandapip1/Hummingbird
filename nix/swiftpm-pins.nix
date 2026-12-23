# SwiftPM dependency pins, mirroring Package.resolved (which is gitignored, so it
# cannot be read from the flake source) and .build/workspace-state.json.
#
# nixpkgs' swiftpm2nix helpers are not used: they assert the workspace-state
# format is version 5 or 6, and SwiftPM 6.2 writes version 7. The generator also
# assumes every dependency is a git checkout, which is not true here --
# SwiftOpenUI is a path dependency and comes from the submodule in the source
# tree, with no revision to pin.
#
# To refresh after changing a dependency, run `swift build` and then, for each
# entry below, read the identity/location/revision/version out of
# .build/workspace-state.json and get the hash with:
#
#   nurl <location> <revision> --json --submodules=true --fetcher=fetchgit
{
  # SwiftPM recomputes this from the manifests and re-resolves (i.e. tries to
  # reach the network, which fails in the sandbox) if the pin file disagrees, so
  # it has to match .build/Package.resolved exactly.
  originHash = "3da49e2d7f8e612426f7a7f5d83bb3afae74c607bace1fa4c1edec9bbb636136";

  deps = {
    swift-asn1 = {
      subpath = "swift-asn1";
      identity = "swift-asn1";
      name = "swift-asn1";
      location = "https://github.com/apple/swift-asn1.git";
      revision = "298eca20ac3bff311aea140d21ee221f1cc04460";
      version = "1.8.1";
      hash = "sha256-589+h9CDOWTqLkyyHV9rwWS0wrXxPc41VC01MTu+lOw=";
    };
    swift-atomics = {
      subpath = "swift-atomics";
      identity = "swift-atomics";
      name = "swift-atomics";
      location = "https://github.com/apple/swift-atomics.git";
      revision = "0442cb5a3f98ab802acb777929fdb446bda11a34";
      version = "1.3.1";
      hash = "sha256-ltWzlf0+XxMCR9xiFVGnQ35DueAp22mPRLadbTfnEPA=";
    };
    swift-collections = {
      subpath = "swift-collections";
      identity = "swift-collections";
      name = "swift-collections";
      location = "https://github.com/apple/swift-collections.git";
      revision = "c423e344e9d88520855da70b8e51c38624895e8b";
      version = "1.7.8";
      hash = "sha256-Hp+lMkL3mpLLBtvNNmRcR+cgQnqxe5ajyJOHFIhh5qo=";
    };
    swift-crypto = {
      subpath = "swift-crypto";
      identity = "swift-crypto";
      name = "swift-crypto";
      location = "https://github.com/apple/swift-crypto.git";
      revision = "da9d28d69ebe3894b18376c8f2395c2f37b8448f";
      version = "4.5.2";
      hash = "sha256-el/xcTRZhTtyoTC8njY0ygsvRvQYeiRVFGDIntcP/IU=";
    };
    swift-nio = {
      subpath = "swift-nio";
      identity = "swift-nio";
      name = "swift-nio";
      location = "https://github.com/apple/swift-nio.git";
      revision = "ba59188d8fe2b3ae302e70d8836c62a0d50fc38d";
      version = "2.106.1";
      hash = "sha256-lWH8793cj55KtUlxUPr4vLydHiyQj4XVYgCLM0qJwjU=";
    };
    swift-qrcode-generator = {
      subpath = "swift-qrcode-generator";
      identity = "swift-qrcode-generator";
      name = "swift-qrcode-generator";
      location = "https://github.com/fwcd/swift-qrcode-generator.git";
      revision = "5ca09b6a2ad190f94aa3d6ddef45b187f8c0343b";
      version = "1.0.3";
      hash = "sha256-WTIn+AYbazzU5xr78H43Pp1OQYmTp9IkTvezBaiXm9M=";
    };
    swift-system = {
      subpath = "swift-system";
      identity = "swift-system";
      name = "swift-system";
      location = "https://github.com/apple/swift-system.git";
      revision = "97add3185a407c9c2a8b5a09578c49bda2706dba";
      version = "1.9.1";
      hash = "sha256-c0AHCN7Nj9C/j8ZBEMk4PMedBTkcqaZj1KZv6uRBAKQ=";
    };
    swiftsoup = {
      subpath = "SwiftSoup";
      identity = "swiftsoup";
      name = "SwiftSoup";
      location = "https://github.com/scinfu/SwiftSoup.git";
      revision = "55eb40465437a832f1d1c8b633fae1ee4adac5f4";
      version = "2.15.1";
      hash = "sha256-B1T5atQXuKZSchWFhwYep54Y95YEAKRGfnnBEUVn+JM=";
    };
  };
}
