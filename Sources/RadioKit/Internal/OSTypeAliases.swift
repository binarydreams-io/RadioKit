//  RadioKit
//  OSTypeAliases.swift
//
//
//  Created by Leonid Frolov on 26.08.2023.
//

#if canImport(UIKit)
  import UIKit

  /// The platform image type used for decoded artwork.
  public typealias RadioArtworkImage = UIImage
  typealias PlatformImage = RadioArtworkImage
  typealias PlatformColor = UIColor
#elseif canImport(Cocoa)
  import Cocoa

  /// The platform image type used for decoded artwork.
  public typealias RadioArtworkImage = NSImage
  typealias PlatformImage = RadioArtworkImage
  typealias PlatformColor = NSColor
#endif
