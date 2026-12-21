//
//  CloudKitSchemaBootstrap.swift
//  UnwatchedShared
//

#if CLOUDKIT_SCHEMA_INIT && !os(watchOS)
import CoreData
import SwiftData
import OSLog

/// Pushes the CloudKit schema for every SwiftData model to the iCloud container's development
/// environment, the way Apple's "Syncing model data across a person's devices" describes.
///
/// Only compiled into the one-off "schema bootstrap" TestFlight build (CI passes
/// CLOUDKIT_SCHEMA_INIT and signs it for the Development CloudKit environment, because
/// `initializeCloudKitSchema` only works there). After it ran once, the CloudKit schema workflow
/// exports the development schema and it is deployed to production. See docs/TESTFLIGHT.md.
enum CloudKitSchemaBootstrap {
    static let containerIdentifier = "iCloud.com.lukesanabria.Unwatched"
    static let statusKey = "cloudKitSchemaBootstrapStatus"

    static func start() {
        Task.detached(priority: .userInitiated) {
            let status: String
            do {
                try run()
                status = "done \(Date.now.ISO8601Format())"
                Log.data.info("CloudKit schema bootstrap: done")
            } catch {
                status = "failed: \(error)"
                Log.data.error("CloudKit schema bootstrap failed: \(error)")
            }
            UserDefaults.standard.set(status, forKey: statusKey)
        }
    }

    private static func run() throws {
        try autoreleasepool {
            guard let model = NSManagedObjectModel.makeManagedObjectModel(for: DataProvider.dbEntries) else {
                throw BootstrapError.noModel
            }
            let url = URL.temporaryDirectory.appending(path: "cloudkit-schema-bootstrap.sqlite")
            let description = NSPersistentStoreDescription(url: url)
            description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(
                containerIdentifier: containerIdentifier
            )
            description.shouldAddStoreAsynchronously = false

            let container = NSPersistentCloudKitContainer(name: "SchemaBootstrap", managedObjectModel: model)
            container.persistentStoreDescriptions = [description]
            var loadError: Error?
            container.loadPersistentStores { _, error in loadError = error }
            if let loadError { throw loadError }

            try container.initializeCloudKitSchema(options: [])

            for store in container.persistentStoreCoordinator.persistentStores {
                try container.persistentStoreCoordinator.remove(store)
            }
        }
    }

    enum BootstrapError: Error {
        case noModel
    }
}
#endif
