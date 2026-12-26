// Dumps the Core Data model SwiftData derives from DataProvider.dbEntries, then asks
// NSPersistentCloudKitContainer for its CloudKit schema with dryRun + printSchema.
import CoreData
import Foundation
import SwiftData
import UnwatchedShared

UserDefaults.standard.set(3, forKey: "com.apple.CoreData.CloudKitDebug")
UserDefaults.standard.set(1, forKey: "com.apple.CoreData.Logging.stderr")

guard let model = NSManagedObjectModel.makeManagedObjectModel(for: DataProvider.dbEntries) else {
    fatalError("no model")
}

func typeName(_ t: NSAttributeDescription.AttributeType) -> String { "\(t.rawValue)" }

var dump: [[String: Any]] = []
for entity in model.entities.sorted(by: { $0.name! < $1.name! }) {
    var attrs: [[String: Any]] = []
    for (name, a) in entity.attributesByName.sorted(by: { $0.key < $1.key }) {
        attrs.append([
            "name": name,
            "type": a.attributeType.rawValue,
            "typeName": a.type.rawValue,
            "class": a.attributeValueClassName ?? "",
            "optional": a.isOptional,
            "transient": a.isTransient,
            "externalBinary": a.allowsExternalBinaryDataStorage,
            "transformer": a.valueTransformerName ?? "",
            "default": a.defaultValue.map { "\($0)" } ?? "",
            "cloudEncrypted": a.allowsCloudEncryption,
        ])
    }
    var rels: [[String: Any]] = []
    for (name, r) in entity.relationshipsByName.sorted(by: { $0.key < $1.key }) {
        rels.append([
            "name": name,
            "destination": r.destinationEntity?.name ?? "",
            "toMany": r.isToMany,
            "inverse": r.inverseRelationship?.name ?? "",
            "ordered": r.isOrdered,
            "optional": r.isOptional,
            "deleteRule": r.deleteRule.rawValue,
        ])
    }
    dump.append(["entity": entity.name!, "abstract": entity.isAbstract,
                 "superentity": entity.superentity?.name ?? "",
                 "uniqueness": entity.uniquenessConstraints.map { $0.map { "\($0)" } },
                 "attributes": attrs, "relationships": rels])
}
let json = try JSONSerialization.data(withJSONObject: dump, options: [.prettyPrinted, .sortedKeys])
try json.write(to: URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "model.json"))
print("MODEL: \(model.entities.count) entities written")

let url = URL.temporaryDirectory.appending(path: "probe-\(UUID().uuidString).sqlite")
let description = NSPersistentStoreDescription(url: url)
description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(
    containerIdentifier: "iCloud.com.lukesanabria.Unwatched")
description.shouldAddStoreAsynchronously = false
let container = NSPersistentCloudKitContainer(name: "Probe", managedObjectModel: model)
container.persistentStoreDescriptions = [description]
var loadError: Error?
container.loadPersistentStores { _, error in loadError = error }
print("LOAD: \(loadError.map { "\($0)" } ?? "ok")")
do {
    try container.initializeCloudKitSchema(options: [.dryRun, .printSchema])
    print("DRYRUN: ok")
} catch {
    print("DRYRUN: failed \(error)")
}
