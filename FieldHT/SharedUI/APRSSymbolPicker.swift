//
//  APRSSymbolPicker.swift
//  FieldHT
//

import SwiftUI
#if SWIFT_PACKAGE
import FieldHTProtocol
#endif
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Row shown in the form (taps to open the picker sheet)

public struct APRSSymbolRow: View {
    let selectedCode: String
    let onSelect: (APRSSymbol) -> Void

    @State private var showingPicker = false

    public init(selectedCode: String, onSelect: @escaping (APRSSymbol) -> Void) {
        self.selectedCode = selectedCode
        self.onSelect = onSelect
    }

    private var selectedSymbol: APRSSymbol? {
        APRSSymbol.symbol(for: selectedCode)
    }

    public var body: some View {
        Button {
            showingPicker = true
        } label: {
            HStack(spacing: 12) {
                Text("Symbol")
                    .foregroundColor(.primary)
                Spacer()
                if let sym = selectedSymbol {
                    APRSSymbolImage(tocall: sym.tocall, size: 28)
                    Text(sym.description)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else if !selectedCode.isEmpty {
                    Text(selectedCode)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundColor(.secondary)
                } else {
                    Text("Choose…")
                        .foregroundColor(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .sheet(isPresented: $showingPicker) {
            APRSSymbolPickerSheet(selectedCode: selectedCode, onSelect: { sym in
                onSelect(sym)
                showingPicker = false
            })
        }
    }
}

// MARK: - Picker sheet

private struct APRSSymbolPickerSheet: View {
    let selectedCode: String
    let onSelect: (APRSSymbol) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filtered: [APRSSymbol] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return APRSSymbol.all }
        return APRSSymbol.all.filter {
            $0.description.lowercased().contains(q) || $0.code.contains(q)
        }
    }

    private let columns = [
        GridItem(.adaptive(minimum: 80, maximum: 100), spacing: 8)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(filtered) { sym in
                        APRSSymbolCell(
                            symbol: sym,
                            isSelected: sym.code == selectedCode
                        ) {
                            onSelect(sym)
                        }
                    }
                }
                .padding()
            }
            #if os(macOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                TextField("Search symbols", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.bar)
            }
            #else
            .searchable(text: $searchText, prompt: "Search symbols")
            #endif
            .navigationTitle("APRS Symbol")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 414, height: 530)
        #endif
    }
}

// MARK: - Individual cell

private struct APRSSymbolCell: View {
    let symbol: APRSSymbol
    let isSelected: Bool
    let onTap: () -> Void

    private static var cellBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                APRSSymbolImage(tocall: symbol.tocall, size: 44)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(isSelected ? Color.accentColor.opacity(0.15) : Self.cellBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                    )
                Text(symbol.description)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol.description)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Image loader

struct APRSSymbolImage: View {
    let tocall: String
    let size: CGFloat

    var body: some View {
        if let image {
            image
                .resizable()
                .interpolation(.medium)
                .frame(width: size, height: size)
        } else {
            Text(tocall)
                .font(.system(size: size * 0.3, design: .monospaced))
                .frame(width: size, height: size)
                .background(fallbackBackground)
                .cornerRadius(4)
        }
    }

    private static let resourceBundle: Bundle = {
        #if SWIFT_PACKAGE
        if let url = Bundle.main.urls(forResourcesWithExtension: "bundle", subdirectory: nil)?
            .first(where: { $0.lastPathComponent.hasSuffix("_FieldHTAPRSUI.bundle") }),
           let packaged = Bundle(url: url) { return packaged }
        if Bundle.main.bundleURL.pathExtension != "app" { return .module }
        #endif
        return .main
    }()

    private var image: Image? {
        let bundle = Self.resourceBundle
        guard let url = bundle.url(forResource: tocall, withExtension: "png", subdirectory: "APRSSymbols")
            ?? bundle.url(forResource: tocall, withExtension: "png") else { return nil }
        #if os(macOS)
        return NSImage(contentsOf: url).map(Image.init(nsImage:))
        #else
        return UIImage(contentsOfFile: url.path).map(Image.init(uiImage:))
        #endif
    }

    private var fallbackBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .tertiarySystemBackground)
        #endif
    }
}
