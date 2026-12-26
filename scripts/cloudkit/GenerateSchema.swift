// Writes the CloudKit schema (.ckdb, the format `xcrun cktool export-schema` prints) that
// NSPersistentCloudKitContainer mirrors the SwiftData models in DataProvider.dbEntries to.
//
// Why generate it: Apple's own generator, initializeCloudKitSchema, needs a signed app with the
// iCloud entitlement, running in the development environment. TestFlight builds always run in
// production, and a CI binary without entitlements is stopped by CloudKit. So this derives the
// schema from the same NSManagedObjectModel SwiftData hands Core Data.
//
// Mapping rules, and where each one comes from:
//   [doc]    Apple, "Reading CloudKit Records for Core Data":
//            https://developer.apple.com/documentation/coredata/reading-cloudkit-records-for-core-data
//   [export] Real `cktool export-schema` output of other apps' development containers after
//            initializeCloudKitSchema ran (see docs/TESTFLIGHT.md, Production schema).
//
// Build and run: scripts/cloudkit/generate-schema.sh (macOS, Xcode 26 or later).

import CoreData
import Foundation
import SwiftData
import UnwatchedShared

struct Field {
    let name: String
    let type: String
}

/// Index flags by CloudKit type, as initializeCloudKitSchema sets them [export].
func flags(_ type: String) -> String {
    switch type {
    case "STRING": return " QUERYABLE SEARCHABLE SORTABLE"
    case "INT64", "DOUBLE", "TIMESTAMP", "BYTES": return " QUERYABLE SORTABLE"
    default: return ""
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

/// Fields for one attribute: `CD_[name]` [doc]. String, Binary Data and Transformable add
/// `CD_[name]_ckAsset` [doc]. Composite attributes (SwiftData's Codable enums and structs) are
/// stored as one BYTES field without an asset field [export].
func fields(for attribute: NSAttributeDescription, in entity: String) -> [Field] {
    let name = "CD_\(attribute.name)"
    switch attribute.attributeType {
    case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType,
         .booleanAttributeType:
        return [Field(name: name, type: "INT64")]
    case .doubleAttributeType, .floatAttributeType:
        return [Field(name: name, type: "DOUBLE")]
    case .dateAttributeType:
        return [Field(name: name, type: "TIMESTAMP")]
    case .UUIDAttributeType, .URIAttributeType:
        return [Field(name: name, type: "STRING")]
    case .stringAttributeType:
        return [Field(name: name, type: "STRING"), Field(name: "\(name)_ckAsset", type: "ASSET")]
    case .binaryDataAttributeType, .transformableAttributeType:
        return [Field(name: name, type: "BYTES"), Field(name: "\(name)_ckAsset", type: "ASSET")]
    case .compositeAttributeType:
        return [Field(name: name, type: "BYTES")]
    default:
        // Decimal, Object ID, Undefined: not used by the models; check the mapping before adding.
        fail("\(entity).\(attribute.name): attribute type \(attribute.attributeType.rawValue) has no known CloudKit mapping")
    }
}

/// System fields and permissions every record type gets [export].
let systemFields = [
    Field(name: "\"___createTime\"", type: "TIMESTAMP"),
    Field(name: "\"___createdBy\"", type: "REFERENCE"),
    Field(name: "\"___etag\"", type: "STRING"),
    Field(name: "\"___modTime\"", type: "TIMESTAMP"),
    Field(name: "\"___modifiedBy\"", type: "REFERENCE"),
    Field(name: "\"___recordID\"", type: "REFERENCE"),
]
let recordGrants = ["GRANT WRITE TO \"_creator\"", "GRANT CREATE TO \"_icloud\"", "GRANT READ TO \"_world\""]

func recordType(_ name: String, fields: [Field], indexed: Bool, grants: [String]) -> String {
    let all = fields.sorted { $0.name.trimmingCharacters(in: ["\""]) < $1.name.trimmingCharacters(in: ["\""]) }
    let width = all.map(\.name.count).max() ?? 0
    var lines = all.map { field -> String in
        let padded = field.name.padding(toLength: width, withPad: " ", startingAt: 0)
        let suffix = indexed && !field.name.hasPrefix("\"") ? flags(field.type) : ""
        return "        \(padded) \(field.type)\(suffix)"
    }
    lines += grants.map { "        \($0)" }
    return "    RECORD TYPE \(name) (\n" + lines.joined(separator: ",\n") + "\n    );\n"
}

guard let model = NSManagedObjectModel.makeManagedObjectModel(for: DataProvider.dbEntries) else {
    fail("SwiftData returned no Core Data model for DataProvider.dbEntries")
}

var types: [String: String] = [:]
var hasManyToMany = false

// One record type per root entity, `CD_[root name]`, holding the fields of the whole
// inheritance hierarchy [doc].
for root in model.entities where root.superentity == nil {
    var byName: [String: Field] = [:]
    func add(_ field: Field, _ entity: String) {
        if let existing = byName[field.name], existing.type != field.type {
            fail("\(entity): \(field.name) is both \(existing.type) and \(field.type)")
        }
        byName[field.name] = field
    }
    add(Field(name: "CD_entityName", type: "STRING"), root.name!) // [doc]
    // Written by NSPersistentCloudKitContainer for moving records between zones [export].
    add(Field(name: "CD_moveReceipt", type: "BYTES"), root.name!)
    add(Field(name: "CD_moveReceipt_ckAsset", type: "ASSET"), root.name!)
    systemFields.forEach { add($0, root.name!) } // No indexes on these [export].

    var stack = [root]
    while let entity = stack.popLast() {
        stack += entity.subentities
        for attribute in entity.attributesByName.values where !attribute.isTransient {
            fields(for: attribute, in: entity.name!).forEach { add($0, entity.name!) }
        }
        for relationship in entity.relationshipsByName.values where !relationship.isTransient {
            guard let inverse = relationship.inverseRelationship else {
                fail("\(entity.name!).\(relationship.name) has no inverse; CloudKit sync needs one")
            }
            if relationship.isOrdered { fail("\(entity.name!).\(relationship.name) is ordered; CloudKit sync can't mirror it") }
            if !relationship.isToMany {
                // To-one side (one-to-one or one-to-many): the related record's name [doc].
                add(Field(name: "CD_\(relationship.name)", type: "STRING"), entity.name!)
            } else if inverse.isToMany {
                hasManyToMany = true // Stored as CDMR records, no field on either side [doc].
            }
            // To-many side of a one-to-many: no field [doc].
        }
    }
    let name = "CD_\(root.name!)"
    types[name] = recordType(name, fields: Array(byName.values), indexed: true, grants: recordGrants)
}

if hasManyToMany {
    // Join records for many-to-many relationships [doc]; field set and indexes [export].
    types["CDMR"] = recordType("CDMR", fields: [
        Field(name: "CD_entityNames", type: "STRING"),
        Field(name: "CD_recordNames", type: "STRING"),
        Field(name: "CD_relationships", type: "STRING"),
    ] + systemFields, indexed: true, grants: recordGrants)
}
// CloudKit's own Users record type, part of every container's schema [export].
types["Users"] = recordType("Users", fields: systemFields + [Field(name: "roles", type: "LIST<INT64>")],
                            indexed: false, grants: ["GRANT WRITE TO \"_creator\"", "GRANT READ TO \"_world\""])

let output = "DEFINE SCHEMA\n\n" + types.keys.sorted().map { types[$0]! }.joined(separator: "\n")
let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "cloudkit/schema.ckdb"
try output.write(toFile: path, atomically: true, encoding: .utf8)
print("Wrote \(path): \(types.count) record types")
