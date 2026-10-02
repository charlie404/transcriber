import Foundation

/// Contenu figé de chaque modèle : dépôt, révision et, pour chaque fichier, sa taille et son
/// empreinte SHA-256.
///
/// FluidAudio télécharge depuis la branche principale des dépôts, sans empreinte attendue : un
/// renommage ou un changement de format en amont cassait le premier lancement de tous les
/// nouveaux utilisateurs, et rien ne garantissait que le fichier reçu était celui qui avait été
/// essayé. Chaque modèle est donc figé sur une révision précise (empreinte de commit Hugging
/// Face), et chaque fichier est vérifié avant d'être posé.
///
/// Relevé le 2 octobre 2026 : chaque révision retenue est celle dont les fichiers sont
/// identiques, octet pour octet, à l'exemplaire avec lequel l'application a été essayée. Pour le
/// diariseur, la tête de la branche a changé le 19 septembre 2026 ; la révision antérieure,
/// essayée, est gardée.
struct ModelManifest: Sendable, Hashable {

    struct File: Sendable, Hashable {
        let path: String
        let size: Int64
        let sha256: String
    }

    /// Dépôt Hugging Face, `propriétaire/nom`.
    let repository: String
    /// Empreinte du commit dont les fichiers sont tirés.
    let revision: String
    /// Dossier local, celui que FluidAudio cherche sous la racine des modèles.
    let folder: String
    let files: [File]

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Adresse d'un fichier à la révision figée, jamais sur la branche principale.
    func url(for file: File) -> URL? {
        let path = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            ?? file.path
        return URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(path)")
    }
}

extension ModelManifest {

    /// parakeet-tdt-0.6b-v3 : 23 fichiers, 483257242 octets.
    static let parakeetV3 = ModelManifest(
        repository: "FluidInference/parakeet-tdt-0.6b-v3-coreml",
        revision: "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe",
        folder: "parakeet-tdt-0.6b-v3",
        files: [
            File(
                path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350"),
            File(
                path: "Decoder.mlmodelc/coremldata.bin", size: 554,
                sha256: "18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99"),
            File(
                path: "Decoder.mlmodelc/metadata.json", size: 3427,
                sha256: "a39e93cd8371b8ded92635c7804fcd0590f0d1dd9415c6d19a0484be073077d9"),
            File(
                path: "Decoder.mlmodelc/model.mil", size: 13110,
                sha256: "ef2a0a281695398a62fde86ac269c68f73d5b578d7ed3b31f2ba91a2d1ea1f35"),
            File(
                path: "Decoder.mlmodelc/weights/weight.bin", size: 23604992,
                sha256: "48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41"),
            File(
                path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
            File(
                path: "Encoder.mlmodelc/coremldata.bin", size: 485,
                sha256: "d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86"),
            File(
                path: "Encoder.mlmodelc/metadata.json", size: 2921,
                sha256: "da24da9cca943fb29d7fa8e376d57fca7cb3aa08ca51b956b0b0e56813f087e9"),
            File(
                path: "Encoder.mlmodelc/model.mil", size: 959769,
                sha256: "ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"),
            File(
                path: "Encoder.mlmodelc/weights/weight.bin", size: 445187200,
                sha256: "e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421"),
            File(
                path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c"),
            File(
                path: "JointDecisionv3.mlmodelc/coremldata.bin", size: 521,
                sha256: "f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342"),
            File(
                path: "JointDecisionv3.mlmodelc/metadata.json", size: 3453,
                sha256: "d9307211b9a37e0f0ac260c7660b1571a3de25841035cfdf9b58fd40425f890f"),
            File(
                path: "JointDecisionv3.mlmodelc/model.mil", size: 11775,
                sha256: "be60732943389a047175111a83f8839f3eb39d4803adafa828a0871b2f39818d"),
            File(
                path: "JointDecisionv3.mlmodelc/weights/weight.bin", size: 12642764,
                sha256: "4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e"),
            File(
                path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
            File(
                path: "Preprocessor.mlmodelc/coremldata.bin", size: 486,
                sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
            File(
                path: "Preprocessor.mlmodelc/metadata.json", size: 2841,
                sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
            File(
                path: "Preprocessor.mlmodelc/model.mil", size: 28181,
                sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
            File(
                path: "Preprocessor.mlmodelc/weights/weight.bin", size: 491072,
                sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
            File(
                path: "config.json", size: 475,
                sha256: "97f19ecccd0fdc730d76fb918090fa8bc64bce8ea4ad43715d5e9c2c7350db66"),
            File(
                path: "parakeet_v3_vocab.json", size: 151122,
                sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
            File(
                path: "parakeet_vocab.json", size: 151122,
                sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
        ])

    /// parakeet-tdt-ctc-110m : 17 fichiers, 227468698 octets.
    static let parakeet110m = ModelManifest(
        repository: "FluidInference/parakeet-tdt-ctc-110m-coreml",
        revision: "9bc92ead6e8f17eca92a869fd578ae76842b82ba",
        folder: "parakeet-tdt-ctc-110m",
        files: [
            File(
                path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "dc7174d25586869ffb33e6c519cfcc882bf04b2f0e527b8b84a38fe4d469f618"),
            File(
                path: "Decoder.mlmodelc/coremldata.bin", size: 562,
                sha256: "407846e00c895ee447ee5795eb61c0437b4d5ed8ae33e603173fb3f79d871151"),
            File(
                path: "Decoder.mlmodelc/metadata.json", size: 3418,
                sha256: "31e061914a0e0106020800ac6b19a66e1d11e9194597dc238babfdfad9bd1163"),
            File(
                path: "Decoder.mlmodelc/model.mil", size: 8765,
                sha256: "5d8fe2126ead2e4467931f563f0ca4d7747a1feee27c75672b66204f0e95feba"),
            File(
                path: "Decoder.mlmodelc/weights/weight.bin", size: 7871040,
                sha256: "dd90b58597ee2c172c672dffe13b1110898ba07394c1a15efc96cc8c6b18411b"),
            File(
                path: "JointDecision.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "42f7757cc6603cf025dd490169edef879c355b62a178243e1ca4d538e762af2f"),
            File(
                path: "JointDecision.mlmodelc/coremldata.bin", size: 583,
                sha256: "9ef957d12add316f594b2e8766202ce2b06341e3e5ebaea35b9ff2c3d7a0f4f7"),
            File(
                path: "JointDecision.mlmodelc/metadata.json", size: 3565,
                sha256: "d41758303b3430b38132b3d76b39bc88c16889be0dc0e8a88803226b891fa9b2"),
            File(
                path: "JointDecision.mlmodelc/model.mil", size: 11768,
                sha256: "b8beac2b60a8b2b33854352784b2d37b3783b10eb262cf761095c8df5bf97d14"),
            File(
                path: "JointDecision.mlmodelc/weights/weight.bin", size: 2798028,
                sha256: "b3f771cb65b190f1873e39629676ed79b65a8361522f451b37bdba8b1106e6ff"),
            File(
                path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "d813d089b82b1edfdc558d902d91421c527c2db4ba85e36c4a611ea99eba8248"),
            File(
                path: "Preprocessor.mlmodelc/coremldata.bin", size: 499,
                sha256: "69e29c6cf43349318661a4aaade4bc0cc124a5780582d283614056cc76eb2907"),
            File(
                path: "Preprocessor.mlmodelc/metadata.json", size: 3133,
                sha256: "c126b295f723abb241ee9b0e855670fb2b4c68a041caaf5149fcf991b3daf307"),
            File(
                path: "Preprocessor.mlmodelc/model.mil", size: 794623,
                sha256: "2dbf6796267859d0677ffe1bc1c41e72320ef5aa23b256cd96a73c21ecf1cc44"),
            File(
                path: "Preprocessor.mlmodelc/weights/weight.bin", size: 215951360,
                sha256: "a1c90b88b52667ee4f349b39994003cc2a9fb1b12c310752399d90c880286a7b"),
            File(
                path: "config.json", size: 2489,
                sha256: "16425286ac0c1dfc63459349237121b955e378f4f9e110a7ced69f4f8afe2525"),
            File(
                path: "parakeet_vocab.json", size: 18136,
                sha256: "1d6e786d0c1842f45fd3a89044b099d4e3abf889ec986101166619d56bdb821e"),
        ])

    /// parakeet-tdt-0.6b-v2 : 22 fichiers, 464413250 octets.
    static let parakeetV2 = ModelManifest(
        repository: "FluidInference/parakeet-tdt-0.6b-v2-coreml",
        revision: "ee09c569f73759e6d44c9bd16766f477b2b36d39",
        folder: "parakeet-tdt-0.6b-v2",
        files: [
            File(
                path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05"),
            File(
                path: "Decoder.mlmodelc/coremldata.bin", size: 554,
                sha256: "d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8"),
            File(
                path: "Decoder.mlmodelc/metadata.json", size: 3427,
                sha256: "90a279b822496316458febc0ce761ab05954fadd9d66aa97bea077a35fc8f2b2"),
            File(
                path: "Decoder.mlmodelc/model.mil", size: 13106,
                sha256: "7b95a5a6b672c652000348a67b6d4d92bb8e176b978c6666fe73c28a4d7ec579"),
            File(
                path: "Decoder.mlmodelc/weights/weight.bin", size: 14429952,
                sha256: "27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba"),
            File(
                path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
            File(
                path: "Encoder.mlmodelc/coremldata.bin", size: 485,
                sha256: "4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030"),
            File(
                path: "Encoder.mlmodelc/metadata.json", size: 2926,
                sha256: "58222fbc48c13c49d9715567803cd50cb9c23e4360462e0f8ffcea59a2c73c63"),
            File(
                path: "Encoder.mlmodelc/model.mil", size: 959769,
                sha256: "ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"),
            File(
                path: "Encoder.mlmodelc/weights/weight.bin", size: 445187200,
                sha256: "4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e"),
            File(
                path: "JointDecision.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7"),
            File(
                path: "JointDecision.mlmodelc/coremldata.bin", size: 534,
                sha256: "e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11"),
            File(
                path: "JointDecision.mlmodelc/metadata.json", size: 2936,
                sha256: "ba8d309417b9acd4a175fdb15687de6a941db2f5b06666a60e7cf3cc8e2d3c3c"),
            File(
                path: "JointDecision.mlmodelc/model.mil", size: 9722,
                sha256: "93bf82042235127cb81ab537dcae47a1c2e7e242ce4ffdaf772981b45eedc4f0"),
            File(
                path: "JointDecision.mlmodelc/weights/weight.bin", size: 3453388,
                sha256: "ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d"),
            File(
                path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8"),
            File(
                path: "Preprocessor.mlmodelc/coremldata.bin", size: 494,
                sha256: "d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6"),
            File(
                path: "Preprocessor.mlmodelc/metadata.json", size: 2974,
                sha256: "fb16c581ff5e1b962e7cb2181ed892cd32f9f84c12b6e80ff3e089f28e35bcbb"),
            File(
                path: "Preprocessor.mlmodelc/model.mil", size: 27166,
                sha256: "3e06d16fd061294c8a75be68c43a3b1ed1f593d4a9c35249e9cdbccadc59721e"),
            File(
                path: "Preprocessor.mlmodelc/weights/weight.bin", size: 298880,
                sha256: "a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc"),
            File(
                path: "config.json", size: 3,
                sha256: "ca3d163bab055381827226140568f3bef7eaac187cebd76878e0b63e9e442356"),
            File(
                path: "parakeet_vocab.json", size: 18762,
                sha256: "57019fe3c745772ca83a1b048a4bb951cd51329504ea33d4d83316b96e279a97"),
        ])

    /// pyannote-community-1 : 23 fichiers, 21776918 octets.
    static let diarizer = ModelManifest(
        repository: "FluidInference/speaker-diarization-coreml",
        revision: "1ed7a662fdc7109e36d822db793ee6eebdaf8594",
        folder: "speaker-diarization",
        files: [
            File(
                path: "Embedding.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "8d6706436639b53830b4dbe8aaf9c9a843f7f582d63e16f3cb8bb7c6ccd58682"),
            File(
                path: "Embedding.mlmodelc/coremldata.bin", size: 704,
                sha256: "4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004"),
            File(
                path: "Embedding.mlmodelc/metadata.json", size: 2818,
                sha256: "1854371eb6b438fb8aeac96afb45c999af7902581c06afdfcd7ff3cb1ce66be5"),
            File(
                path: "Embedding.mlmodelc/model.mil", size: 78432,
                sha256: "22fa958aef72a561c21f874a07cbdcd30fdf40ee961c0bc2fb67c119273b46d3"),
            File(
                path: "Embedding.mlmodelc/weights/weight.bin", size: 13412288,
                sha256: "99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b"),
            File(
                path: "FBank.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "0e8bd3a8b82ac123580989f490e4d9245127c535857630b543311268accc3f0a"),
            File(
                path: "FBank.mlmodelc/coremldata.bin", size: 853,
                sha256: "57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759"),
            File(
                path: "FBank.mlmodelc/metadata.json", size: 3409,
                sha256: "2623785f5d186893b82d01e84aa33a7704ef763c3309e02055f22dc9d871ce9a"),
            File(
                path: "FBank.mlmodelc/model.mil", size: 15667,
                sha256: "27aaeb21569e81bdbe2eef87789f50a37cfea800039bd134448a9417de2f30ed"),
            File(
                path: "FBank.mlmodelc/weights/weight.bin", size: 1776896,
                sha256: "9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36"),
            File(
                path: "PldaRho.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "8940ea6044dbcbefa22da8cc41e0b485e1fb5ed89aecaf37c6e0c483a97ddcd7"),
            File(
                path: "PldaRho.mlmodelc/coremldata.bin", size: 763,
                sha256: "4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418"),
            File(
                path: "PldaRho.mlmodelc/metadata.json", size: 2749,
                sha256: "b314cf25a93e46b4076883a6f5a2f8848b73c3851bd9d36074d067f35a1c7945"),
            File(
                path: "PldaRho.mlmodelc/model.mil", size: 7613,
                sha256: "83aee2e5310d19b5f202aea97d07a0e12102556d1b32ef3ed08b36f7f9725041"),
            File(
                path: "PldaRho.mlmodelc/weights/weight.bin", size: 200192,
                sha256: "80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36"),
            File(
                path: "Segmentation.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "64265f8e7ad41a5f68d630c15288c2499cca5892ad49e20096819cdeac004cdb"),
            File(
                path: "Segmentation.mlmodelc/coremldata.bin", size: 812,
                sha256: "ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc"),
            File(
                path: "Segmentation.mlmodelc/metadata.json", size: 3410,
                sha256: "88dbf0b07208fe142e1729c2b4c974ad3599fcb2ae5d5f18fce782b225384124"),
            File(
                path: "Segmentation.mlmodelc/model.mil", size: 43063,
                sha256: "d37e4ce30b406a6b34f765f769b9baed3178cc0c2b2e299c641daa43a052dd3f"),
            File(
                path: "Segmentation.mlmodelc/weights/weight.bin", size: 5959360,
                sha256: "c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2"),
            File(
                path: "config.json", size: 2,
                sha256: "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a"),
            File(
                path: "plda-parameters.json", size: 89416,
                sha256: "38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f"),
            File(
                path: "xvector-transform.json", size: 177499,
                sha256: "f7cd5cc16e63e2d89db052a23018ecfc47a311998ed1e9e39838fbac65048688"),
        ])

    /// silero-vad : 6 fichiers, 1063427 octets.
    static let voiceActivity = ModelManifest(
        repository: "FluidInference/silero-vad-coreml",
        revision: "b419383c55c110e2c9271fa6ee0ea83d03c70d96",
        folder: "silero-vad",
        files: [
            File(
                path: "config.json", size: 2,
                sha256: "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a"),
            File(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/analytics/coremldata.bin", size: 243,
                sha256: "8067594eb3126ab8318af507f0c00cabfed40d5fedb8a0ee5075dd02e903d909"),
            File(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/coremldata.bin", size: 625,
                sha256: "7db35a4fd995222a7fb0129713473b15d1462572ab4a2e5e4d56bcaad9e40f41"),
            File(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/metadata.json", size: 3335,
                sha256: "2740be542c611e1ba358e1849b4e265c65cdf0b17192767e1e5de86a31ac94d6"),
            File(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/model.mil", size: 176918,
                sha256: "c6a9d1bf22d413265da0a07a1d14151c3ea2fad296b3aa5859275b33ef1c3270"),
            File(
                path: "silero-vad-unified-256ms-v6.2.1.mlmodelc/weights/weight.bin", size: 882304,
                sha256: "53ecc8b5081146140ab654c89109cf001f2183abddd7a2411c5081feeffff063"),
        ])
}
