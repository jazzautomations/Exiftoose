import .reader;
import .output;
import base64;

let MAX_IPTC_DATASETS = 4096;
let IPTC_TEXT = 0;
let IPTC_NUMBER = 1;
let IPTC_DATE = 2;
let IPTC_TIME = 3;
let IPTC_LIST = 4;
let IPTC_BYTE = 5;
let IPTC_ENUM = 6;
let IPTC_CYCLE = 7;
let IPTC_CHARSET = 8;
let IPTC_STRING_ENUM = 9;
let IPTC_NUMBER_ENUM = 10;
let IPTC_BINARY = 11;
let IPTC_PICTURE = 12;
let IPTC_HISTORY = 13;

struct IptcTag {
    record: i64,
    id: i64,
    name: const u8[:],
    form: i64,
}

let IPTC_TAGS = [
    // The writer uses this entry for the Application Record version.
    IptcTag { record: 2, id: 0, name: "ApplicationRecordVersion", form: IPTC_NUMBER },
    IptcTag { record: 1, id: 0, name: "EnvelopeRecordVersion", form: IPTC_NUMBER },
    IptcTag { record: 1, id: 5, name: "Destination", form: IPTC_LIST },
    IptcTag { record: 1, id: 20, name: "FileFormat", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 1, id: 22, name: "FileVersion", form: IPTC_NUMBER },
    IptcTag { record: 1, id: 30, name: "ServiceIdentifier", form: IPTC_TEXT },
    IptcTag { record: 1, id: 40, name: "EnvelopeNumber", form: IPTC_TEXT },
    IptcTag { record: 1, id: 50, name: "ProductID", form: IPTC_LIST },
    IptcTag { record: 1, id: 60, name: "EnvelopePriority", form: IPTC_BYTE },
    IptcTag { record: 1, id: 70, name: "DateSent", form: IPTC_DATE },
    IptcTag { record: 1, id: 80, name: "TimeSent", form: IPTC_TIME },
    IptcTag { record: 1, id: 90, name: "CodedCharacterSet", form: IPTC_CHARSET },
    IptcTag { record: 1, id: 100, name: "UniqueObjectName", form: IPTC_TEXT },
    IptcTag { record: 1, id: 120, name: "ARMIdentifier", form: IPTC_NUMBER },
    IptcTag { record: 1, id: 122, name: "ARMVersion", form: IPTC_NUMBER },
    IptcTag { record: 2, id: 3, name: "ObjectTypeReference", form: IPTC_TEXT },
    IptcTag { record: 2, id: 4, name: "ObjectAttributeReference", form: IPTC_LIST },
    IptcTag { record: 2, id: 5, name: "ObjectName", form: IPTC_TEXT },
    IptcTag { record: 2, id: 7, name: "EditStatus", form: IPTC_TEXT },
    IptcTag { record: 2, id: 8, name: "EditorialUpdate", form: IPTC_ENUM },
    IptcTag { record: 2, id: 10, name: "Urgency", form: IPTC_BYTE },
    IptcTag { record: 2, id: 12, name: "SubjectReference", form: IPTC_LIST },
    IptcTag { record: 2, id: 15, name: "Category", form: IPTC_TEXT },
    IptcTag { record: 2, id: 20, name: "SupplementalCategories", form: IPTC_LIST },
    IptcTag { record: 2, id: 22, name: "FixtureIdentifier", form: IPTC_TEXT },
    IptcTag { record: 2, id: 25, name: "Keywords", form: IPTC_LIST },
    IptcTag { record: 2, id: 42, name: "ActionAdvised", form: IPTC_ENUM },
    IptcTag { record: 2, id: 45, name: "ReferenceService", form: IPTC_LIST },
    IptcTag { record: 2, id: 47, name: "ReferenceDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 50, name: "ReferenceNumber", form: IPTC_LIST },
    IptcTag { record: 2, id: 26, name: "ContentLocationCode", form: IPTC_LIST },
    IptcTag { record: 2, id: 27, name: "ContentLocationName", form: IPTC_LIST },
    IptcTag { record: 2, id: 30, name: "ReleaseDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 35, name: "ReleaseTime", form: IPTC_TIME },
    IptcTag { record: 2, id: 37, name: "ExpirationDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 38, name: "ExpirationTime", form: IPTC_TIME },
    IptcTag { record: 2, id: 40, name: "SpecialInstructions", form: IPTC_TEXT },
    IptcTag { record: 2, id: 55, name: "DateCreated", form: IPTC_DATE },
    IptcTag { record: 2, id: 60, name: "TimeCreated", form: IPTC_TIME },
    IptcTag { record: 2, id: 62, name: "DigitalCreationDate", form: IPTC_DATE },
    IptcTag { record: 2, id: 63, name: "DigitalCreationTime", form: IPTC_TIME },
    IptcTag { record: 2, id: 65, name: "OriginatingProgram", form: IPTC_TEXT },
    IptcTag { record: 2, id: 70, name: "ProgramVersion", form: IPTC_TEXT },
    IptcTag { record: 2, id: 75, name: "ObjectCycle", form: IPTC_CYCLE },
    IptcTag { record: 2, id: 80, name: "By-line", form: IPTC_LIST },
    IptcTag { record: 2, id: 85, name: "By-lineTitle", form: IPTC_LIST },
    IptcTag { record: 2, id: 90, name: "City", form: IPTC_TEXT },
    IptcTag { record: 2, id: 92, name: "Sub-location", form: IPTC_TEXT },
    IptcTag { record: 2, id: 95, name: "Province-State", form: IPTC_TEXT },
    IptcTag { record: 2, id: 100, name: "Country-PrimaryLocationCode", form: IPTC_TEXT },
    IptcTag { record: 2, id: 101, name: "Country-PrimaryLocationName", form: IPTC_TEXT },
    IptcTag { record: 2, id: 103, name: "OriginalTransmissionReference", form: IPTC_TEXT },
    IptcTag { record: 2, id: 105, name: "Headline", form: IPTC_TEXT },
    IptcTag { record: 2, id: 110, name: "Credit", form: IPTC_TEXT },
    IptcTag { record: 2, id: 115, name: "Source", form: IPTC_TEXT },
    IptcTag { record: 2, id: 116, name: "CopyrightNotice", form: IPTC_TEXT },
    IptcTag { record: 2, id: 118, name: "Contact", form: IPTC_LIST },
    IptcTag { record: 2, id: 120, name: "Caption-Abstract", form: IPTC_TEXT },
    IptcTag { record: 2, id: 121, name: "LocalCaption", form: IPTC_TEXT },
    IptcTag { record: 2, id: 122, name: "Writer-Editor", form: IPTC_LIST },
    IptcTag { record: 2, id: 125, name: "RasterizedCaption", form: IPTC_BINARY },
    IptcTag { record: 2, id: 130, name: "ImageType", form: IPTC_TEXT },
    IptcTag { record: 2, id: 131, name: "ImageOrientation", form: IPTC_STRING_ENUM },
    IptcTag { record: 2, id: 135, name: "LanguageIdentifier", form: IPTC_TEXT },
    IptcTag { record: 2, id: 150, name: "AudioType", form: IPTC_STRING_ENUM },
    IptcTag { record: 2, id: 151, name: "AudioSamplingRate", form: IPTC_TEXT },
    IptcTag { record: 2, id: 152, name: "AudioSamplingResolution", form: IPTC_TEXT },
    IptcTag { record: 2, id: 153, name: "AudioDuration", form: IPTC_TEXT },
    IptcTag { record: 2, id: 154, name: "AudioOutcue", form: IPTC_TEXT },
    IptcTag { record: 2, id: 184, name: "JobID", form: IPTC_TEXT },
    IptcTag { record: 2, id: 185, name: "MasterDocumentID", form: IPTC_TEXT },
    IptcTag { record: 2, id: 186, name: "ShortDocumentID", form: IPTC_TEXT },
    IptcTag { record: 2, id: 187, name: "UniqueDocumentID", form: IPTC_TEXT },
    IptcTag { record: 2, id: 188, name: "OwnerID", form: IPTC_TEXT },
    IptcTag { record: 2, id: 200, name: "ObjectPreviewFileFormat", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 2, id: 201, name: "ObjectPreviewFileVersion", form: IPTC_NUMBER },
    IptcTag { record: 2, id: 202, name: "ObjectPreviewData", form: IPTC_BINARY },
    IptcTag { record: 2, id: 225, name: "ClassifyState", form: IPTC_TEXT },
    IptcTag { record: 2, id: 228, name: "SimilarityIndex", form: IPTC_TEXT },
    IptcTag { record: 2, id: 230, name: "DocumentNotes", form: IPTC_TEXT },
    IptcTag { record: 2, id: 231, name: "DocumentHistory", form: IPTC_HISTORY },
    IptcTag { record: 2, id: 232, name: "ExifCameraInfo", form: IPTC_TEXT },
    IptcTag { record: 2, id: 255, name: "CatalogSets", form: IPTC_LIST },
    IptcTag { record: 3, id: 0, name: "NewsPhotoVersion", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 10, name: "IPTCPictureNumber", form: IPTC_PICTURE },
    IptcTag { record: 3, id: 20, name: "IPTCImageWidth", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 30, name: "IPTCImageHeight", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 40, name: "IPTCPixelWidth", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 50, name: "IPTCPixelHeight", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 55, name: "SupplementalType", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 60, name: "ColorRepresentation", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 64, name: "InterchangeColorSpace", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 65, name: "ColorSequence", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 66, name: "ICC_Profile", form: IPTC_BINARY },
    IptcTag { record: 3, id: 70, name: "ColorCalibrationMatrix", form: IPTC_BINARY },
    IptcTag { record: 3, id: 80, name: "LookupTable", form: IPTC_BINARY },
    IptcTag { record: 3, id: 84, name: "NumIndexEntries", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 85, name: "ColorPalette", form: IPTC_BINARY },
    IptcTag { record: 3, id: 86, name: "IPTCBitsPerSample", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 90, name: "SampleStructure", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 100, name: "ScanningDirection", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 102, name: "IPTCImageRotation", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 110, name: "DataCompressionMethod", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 120, name: "QuantizationMethod", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 125, name: "EndPoints", form: IPTC_BINARY },
    IptcTag { record: 3, id: 130, name: "ExcursionTolerance", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 3, id: 135, name: "BitsPerComponent", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 140, name: "MaximumDensityRange", form: IPTC_NUMBER },
    IptcTag { record: 3, id: 145, name: "GammaCompensatedValue", form: IPTC_NUMBER },
    IptcTag { record: 7, id: 10, name: "SizeMode", form: IPTC_NUMBER_ENUM },
    IptcTag { record: 7, id: 20, name: "MaxSubfileSize", form: IPTC_NUMBER },
    IptcTag { record: 7, id: 90, name: "ObjectSizeAnnounced", form: IPTC_NUMBER },
    IptcTag { record: 7, id: 95, name: "MaximumObjectSize", form: IPTC_NUMBER },
    IptcTag { record: 8, id: 10, name: "SubFile", form: IPTC_BINARY },
    IptcTag { record: 9, id: 10, name: "ConfirmedObjectSize", form: IPTC_NUMBER },
];

fn iptc_write_supported(tag: IptcTag) -> bool {
    if tag.record == 1 { return tag.id == 90; }
    if tag.record != 2 { return false; }
    for id in [0, 3, 5, 7, 8, 10, 12, 15, 20, 22, 25, 26, 27, 30, 35, 37, 38, 40,
               42, 45, 47, 50, 55, 60, 62, 63, 65, 75, 80, 85, 90, 92, 95, 100, 101,
               103, 105, 110, 115, 116, 118, 120, 122, 135] {
        if tag.id == id { return true; }
    }
    return false;
}

struct IptcDataset {
    field: i64,
    offset: i64,
    length: i64,
    utf8: bool,
    next: i64,
}

fn iptc_text(value: const u8[:], utf8: bool) -> u8[>..] {
    var text: u8[>..] = [];
    if utf8 { append_utf8(text, value); }
    else {
        let windows = [0x20ac, 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021,
                       0x2c6, 0x2030, 0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f,
                       0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014,
                       0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178];
        for byte in value {
            let codepoint = if byte >= 0x80 && byte <= 0x9f { windows[byte - 0x80] } else { byte };
            push_utf8(text, codepoint);
        }
    }
    return text;
}

fn iptc_digits(value: const u8[:]) -> bool {
    for byte in value { if byte < '0' || byte > '9' { return false; } }
    return true;
}

fn iptc_date(value: const u8[:]) -> u8[>..] {
    if value.len >= 8 && iptc_digits(value[..4]) {
        var month = 4;
        while month < value.len && !iptc_digits(value[month..month + 1]) { month += 1; }
        if within(value.len, month, 2) && iptc_digits(value[month..month + 2]) {
            var day = month + 2;
            while day < value.len && !iptc_digits(value[day..day + 1]) { day += 1; }
            if value.len - day == 2 && iptc_digits(value[day..]) {
                return str(value[..4], ":", value[month..month + 2], ":", value[day..]);
            }
        }
    }
    return str(value);
}

fn iptc_time(value: const u8[:]) -> u8[>..] {
    var text: u8[>..] = [];
    var pos = 0;
    if value.len >= 6 && iptc_digits(value[..6]) {
        text.append(str(value[..2], ":", value[2..4], ":", value[4..6]));
        pos = 6;
    }
    for byte in value[pos..] { text.push(if byte == ' ' { ':' } else { byte }); }
    let timezone = text.len - 5;
    if timezone >= 0 && (text[timezone] == '+' || text[timezone] == '-') &&
       iptc_digits(text[timezone + 1..]) {
        let minute_tens = text[timezone + 3];
        let minute_units = text[timezone + 4];
        text[timezone + 3] = ':';
        text[timezone + 4] = minute_tens;
        text.push(minute_units);
    }
    return text;
}

fn iptc_enum_label(name: const u8[:], value: const u8[:]) -> const u8[:] {
    if name == "EditorialUpdate" && value == "01" { return "Additional language"; }
    if name == "ActionAdvised" {
        if value == "01" { return "Object Kill"; }
        if value == "02" { return "Object Replace"; }
        if value == "03" { return "Object Append"; }
        if value == "04" { return "Object Reference"; }
    }
    if name == "ObjectCycle" {
        if value == "a" { return "Morning"; }
        if value == "p" { return "Evening"; }
        if value == "b" { return "Both Morning and Evening"; }
    }
    if name == "ImageOrientation" {
        if value == "P" { return "Portrait"; }
        if value == "L" { return "Landscape"; }
        if value == "S" { return "Square"; }
    }
    if name == "Urgency" || name == "EnvelopePriority" {
        if value == "0" { return "0 (reserved)"; }
        if value == "1" { return "1 (most urgent)"; }
        if value == "5" { return "5 (normal urgency)"; }
        if value == "8" { return "8 (least urgent)"; }
        if value == "9" { return "9 (user-defined priority)"; }
        if value.len == 1 && iptc_digits(value) { return value; }
    }
    return "";
}

fn iptc_audio_type(value: const u8[:]) -> u8[>..] {
    if value == "0T" { return str("Text Only"); }
    if value.len == 2 && (value[0] == '1' || value[0] == '2') {
        let description = if value[1] == 'A' { "Actuality" }
                          else if value[1] == 'C' { "Question and Answer Session" }
                          else if value[1] == 'M' { "Music" }
                          else if value[1] == 'Q' { "Response to a Question" }
                          else if value[1] == 'R' { "Raw Sound" }
                          else if value[1] == 'S' { "Scener" }
                          else if value[1] == 'V' { "Voicer" }
                          else if value[1] == 'W' { "Wrap" }
                          else { "" };
        if description.len > 0 { return str(if value[0] == '1' { "Mono " } else { "Stereo " }, description); }
    }
    return str("Unknown (", value, ")");
}

fn iptc_number_label(field: IptcTag, number: i64) -> const u8[:] {
    if field.name == "FileFormat" || field.name == "ObjectPreviewFileFormat" {
        let labels = ["No ObjectData", "IPTC-NAA Digital Newsphoto Parameter Record",
                      "IPTC7901 Recommended Message Format", "Tagged Image File Format (Adobe/Aldus Image data)",
                      "Illustrator (Adobe Graphics data)", "AppleSingle (Apple Computer Inc)", "NAA 89-3 (ANPA 1312)",
                      "MacBinary II", "IPTC Unstructured Character Oriented File Format (UCOFF)",
                      "United Press International ANPA 1312 variant", "United Press International Down-Load Message",
                      "JPEG File Interchange (JFIF)", "Photo-CD Image-Pac (Eastman Kodak)",
                      "Bit Mapped Graphics File [.BMP] (Microsoft)", "Digital Audio File [.WAV] (Microsoft & Creative Labs)",
                      "Audio plus Moving Video [.AVI] (Microsoft)", "PC DOS/Windows Executable Files [.COM][.EXE]",
                      "Compressed Binary File [.ZIP] (PKWare Inc)", "Audio Interchange File Format AIFF (Apple Computer Inc)",
                      "RIFF Wave (Microsoft Corporation)", "Freehand (Macromedia/Aldus)",
                      "Hypertext Markup Language [.HTML] (The Internet Society)", "MPEG 2 Audio Layer 2 (Musicom), ISO/IEC",
                      "MPEG 2 Audio Layer 3, ISO/IEC", "Portable Document File [.PDF] Adobe", "News Industry Text Format (NITF)",
                      "Tape Archive [.TAR]", "Tidningarnas Telegrambyra NITF version (TTNITF DTD)",
                      "Ritzaus Bureau NITF version (RBNITF DTD)", "Corel Draw [.CDR]"];
        if number < labels.len { return labels[number]; }
    }
    if field.name == "SupplementalType" {
        let labels = ["Main Image", "Reduced Resolution Image", "Logo", "Rasterized Caption"];
        if number < labels.len { return labels[number]; }
    }
    if field.name == "InterchangeColorSpace" {
        let labels = ["", "X,Y,Z CIE", "RGB SMPTE", "Y,U,V (K) (D65)", "RGB Device Dependent",
                      "CMY (K) Device Dependent", "Lab (K) CIE", "YCbCr", "sRGB"];
        if number < labels.len { return labels[number]; }
    }
    if field.name == "SampleStructure" {
        let labels = ["OrthogonalConstangSampling", "Orthogonal4-2-2Sampling", "CompressionDependent"];
        if number < labels.len { return labels[number]; }
    }
    if field.name == "ScanningDirection" {
        let labels = ["L-R, Top-Bottom", "R-L, Top-Bottom", "L-R, Bottom-Top", "R-L, Bottom-Top",
                      "Top-Bottom, L-R", "Bottom-Top, L-R", "Top-Bottom, R-L", "Bottom-Top, R-L"];
        if number < labels.len { return labels[number]; }
    }
    if field.name == "QuantizationMethod" {
        let labels = ["Linear Reflectance/Transmittance", "Linear Density", "IPTC Ref B", "Linear Dot Percent",
                      "AP Domestic Analogue", "Compression Method Specific", "Color Space Specific", "Gamma Compensated"];
        if number < labels.len { return labels[number]; }
    }
    if field.name == "ExcursionTolerance" {
        if number == 0 { return "Not Allowed"; }
        if number == 1 { return "Allowed"; }
    }
    if field.name == "SizeMode" {
        if number == 0 { return "Size Not Known"; }
        if number == 1 { return "Size Known"; }
    }
    return "";
}

fn iptc_color_representation(number: i64) -> u8[>..] {
    if number == 0 { return str("No Image, Single Frame"); }
    if number == 0x100 { return str("Monochrome, Single Frame"); }
    let layout = number & 0xff;
    let components = number >> 8;
    if (components == 3 || components == 4) && layout <= 5 {
        let labels = ["Single Frame", "Frame Sequential in Multiple Objects", "Frame Sequential in One Object",
                      "Line Sequential", "Pixel Sequential", "Special Interleaving"];
        return str(components, " Components, ", labels[layout]);
    }
    var hex: u8[>..] = [];
    let digits = "0123456789abcdef";
    var shift = 60;
    while shift > 0 && number >> shift == 0 { shift -= 4; }
    while shift >= 0 {
        hex.push(digits[(number >> shift) & 15]);
        shift -= 4;
    }
    return str("Unknown (0x", hex, ")");
}

fn iptc_number(field: IptcTag, value: const u8[:], numeric: bool) -> u8[>..] {
    if value.len > 7 { return iptc_text(value, true); }
    var number = 0;
    for byte in value { number = (number << 8) | byte; }
    if numeric || field.form == IPTC_NUMBER { return str(number); }
    if field.name == "IPTCImageRotation" && number < 4 { return str(number * 90); }
    if field.name == "ColorRepresentation" { return iptc_color_representation(number); }
    let label = iptc_number_label(field, number);
    if label.len != 0 { return str(label); }
    return str("Unknown (", number, ")");
}

fn iptc_charset(value: const u8[:], numeric: bool) -> u8[>..] {
    if numeric { return iptc_text(value, true); }
    if value == "\x1b%G" { return str("UTF8"); }
    var label: u8[>..] = [];
    for byte in value {
        if label.len > 0 { label.append(if byte == 0x1b { ", " } else { " " }); }
        if byte == 0x1b { label.append("ESC"); }
        else { label.push(byte); }
    }
    return label;
}

fn iptc_picture_number(value: const u8[:]) -> u8[>..] {
    if value.len < 16 { return str("<format error>"); }
    let maker = uint16(value, 0, false);
    let names = ["", "Associated Press, USA", "Eastman Kodak Co, USA", "Hasselblad Electronic Imaging, Sweden",
                 "Tecnavia SA, Switzerland", "Nikon Corporation, Japan", "Coatsworth Communications Inc, Canada",
                 "Agence France Presse, France", "T/One Inc, USA", "Associated Newspapers, UK", "Reuters London",
                 "Sandia Imaging Systems Inc, USA", "Visualize, Spain"];
    var end = 14;
    while end > 6 && (value[end - 1] == 0 || value[end - 1] == ' ') { end -= 1; }
    let date = iptc_date(value[6..end]);
    let details = str(", equip ", uint32(value, 2, false), ", ", date, ", no. ", uint16(value, 14, false));
    if maker > 0 && maker < names.len { return str(maker, " (", names[maker], ")", details); }
    return str(maker, details);
}

fn iptc_value(field: IptcTag, value: const u8[:], utf8: bool, numeric: bool) -> u8[>..] {
    if field.form == IPTC_NUMBER || field.form == IPTC_NUMBER_ENUM { return iptc_number(field, value, numeric); }
    var end = value.len;
    while end > 0 && value[end - 1] == 0 { end -= 1; }
    let raw = value[..end];
    if field.form == IPTC_DATE { return iptc_date(raw); }
    if field.form == IPTC_TIME { return iptc_time(raw); }
    if field.form == IPTC_CHARSET { return iptc_charset(raw, numeric); }
    if field.form == IPTC_PICTURE && !numeric { return iptc_picture_number(raw); }
    var decoded = iptc_text(raw, utf8);
    if field.form == IPTC_HISTORY {
        var history: u8[>..] = [];
        var prev_null = false;
        for byte in decoded {
            if byte != 0 { history.push(byte); }
            else if !prev_null { history.push('\n'); }
            prev_null = byte == 0;
        }
        return history;
    }
    if numeric { return decoded; }
    if field.name == "AudioType" { return iptc_audio_type(decoded); }
    if field.form == IPTC_ENUM || field.form == IPTC_BYTE || field.form == IPTC_CYCLE || field.form == IPTC_STRING_ENUM {
        let label = iptc_enum_label(field.name, decoded);
        if label.len > 0 { return str(label); }
        if decoded.len > 0 || field.name != "ActionAdvised" { return str("Unknown (", decoded, ")"); }
    }
    return decoded;
}

fn iptc_binary_value(field: IptcTag, value: const u8[:]) -> u8[>..] {
    // ExifTool infers an integer from very short, untyped binary datasets.
    if field.record >= 3 && value.len <= 4 && value.len != 3 {
        for byte in value {
            if byte <= 8 { return iptc_number(field, value, true); }
        }
    }
    return str(value);
}

fn iptc_base64(value: const u8[:]) -> u8[>..] {
    var output: u8[>..] = [];
    output.append("base64:");
    base64::encode(output, value);
    return output;
}

fn iptc_display_value(data: const u8[:], dataset: IptcDataset, field: IptcTag, options: Options) -> u8[>..] {
    let raw = data[dataset.offset..dataset.offset + dataset.length];
    if field.form == IPTC_BINARY {
        let value = iptc_binary_value(field, raw);
        if !options.binary { return packet_description(value.len); }
        if options.json && !options.custom_separator && !packet_json_text(value) { return iptc_base64(value); }
        return value;
    }
    let value = iptc_value(field, raw, dataset.utf8, options.numeric);
    var visible: u8[>..] = [];
    for byte in value {
        if options.json && byte == 0 { continue; }
        visible.push(if !options.json && !options.binary && (byte < 32 || byte == 127) { '.' } else { byte });
    }
    return visible;
}

fn iptc_is_list(field: IptcTag) -> bool {
    return field.form == IPTC_LIST || (field.record == 2 && field.id == 47) || field.record == 8;
}

fn emit_iptc(data: const u8[:], datasets: const IptcDataset[:], first: const i64[:], last: const i64[:],
             out: u8[>..]&, keys: EmittedTag[>..]&, options: Options, tags: u8[:][:]) {
    for dataset, index in datasets {
        let field = IPTC_TAGS[dataset.field];
        let list = iptc_is_list(field);
        if list && first[dataset.field] != index { continue; }
        if !list && (options.json || !options.duplicates) && last[dataset.field] != index { continue; }
        if !start_tag(out, keys, options, tags, "IPTC", field.name) { continue; }
        if list && dataset.next >= 0 {
            if writes_list_array(options) { out.push('['); }
            var joined: u8[>..] = [];
            var current = index;
            while current >= 0 {
                let item = iptc_display_value(data, datasets[current], field, options);
                append_list_item(out, joined, options, item, current == index);
                current = datasets[current].next;
            }
            if options.binary && options.json && options.custom_separator && field.form == IPTC_BINARY &&
               !packet_json_text(joined) { finish_list(out, iptc_base64(joined), options); }
            else { finish_list(out, joined, options); }
        } else {
            let value = iptc_display_value(data, dataset, field, options);
            if options.json {
                if options.binary && options.custom_separator && field.form == IPTC_BINARY && !packet_json_text(value) {
                    format_list_json_value(out, iptc_base64(value));
                } else { format_list_json_value(out, value); }
            } else { out.append(value); }
        }
    }
}

fn iptc_field(record: i64, id: i64) -> i64 {
    for field, index in IPTC_TAGS { if field.record == record && field.id == id { return index; } }
    return -1;
}

fn read_iptc(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
             options: Options, tags: u8[:][:]) -> bool {
    var datasets: IptcDataset[>..] = [];
    var first: i64[IPTC_TAGS.len] = [-1; IPTC_TAGS.len];
    var last: i64[IPTC_TAGS.len] = [-1; IPTC_TAGS.len];
    var offset = 0;
    var count = 0;
    var utf8 = false;
    while offset < data.len {
        if data[offset] == 0 {
            for byte in data[offset..] { if byte != 0 { return false; } }
            break;
        }
        if count >= MAX_IPTC_DATASETS || !within(data.len, offset, 5) || data[offset] != 0x1c { return false; }
        let record = data[offset + 1] as i64;
        let id = data[offset + 2] as i64;
        var length = uint16(data, offset + 3, false);
        offset += 5;
        count += 1;
        if (length & 0x8000) != 0 {
            let bytes = length & 0x7fff;
            if bytes > 8 || !within(data.len, offset, bytes) { return false; }
            length = 0;
            for byte in data[offset..offset + bytes] {
                if length > data.len / 256 { return false; }
                length = (length << 8) | byte;
            }
            offset += bytes;
        }
        if !within(data.len, offset, length) { return false; }
        if record == 1 && id == 90 {
            utf8 = length >= 2 && data[offset..offset + 2] == "\x1b%";
        }
        let field = iptc_field(record, id);
        if field >= 0 {
            let index = datasets.len;
            if first[field] < 0 { first[field] = index; }
            else { datasets[last[field]].next = index; }
            last[field] = index;
            datasets.push(IptcDataset { field: field, offset: offset, length: length,
                                        utf8: record == 1 || utf8, next: -1 });
        }
        offset += length;
    }
    emit_iptc(data, datasets, first[..], last[..], out, keys, options, tags);
    return true;
}

fn read_photoshop(data: const u8[:], out: u8[>..]&, keys: EmittedTag[>..]&,
                  options: Options, tags: u8[:][:]) -> bool {
    var offset = 0;
    while offset < data.len {
        if !within(data.len, offset, 7) || data[offset..offset + 4] != "8BIM" { return false; }
        let id = uint16(data, offset + 4, false);
        let name_size = 1 + (data[offset + 6] as i64);
        offset += 6 + name_size + (name_size & 1);
        if !within(data.len, offset, 4) { return false; }
        let length = uint32(data, offset, false);
        offset += 4;
        let padded = length + (length & 1);
        if !within(data.len, offset, padded) { return false; }
        if id == 0x0404 && !read_iptc(data[offset..offset + length], out, keys, options, tags) {
            return false;
        }
        offset += padded;
    }
    return true;
}
