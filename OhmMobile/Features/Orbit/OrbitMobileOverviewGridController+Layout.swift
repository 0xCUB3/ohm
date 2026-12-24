import UIKit

extension OrbitMobileOverviewGridController {
    // MARK: - Actions - Layout

    /// How the open tabs' cards lie: so many across, of a shape and so far apart.
    private struct Cards {
        let columns: Int
        /// A card's width over its height.
        let aspect: CGFloat
        let spacing: CGFloat

        init(width: CGFloat, traits: UITraitCollection) {
            if traits.verticalSizeClass == .compact {
                (columns, aspect, spacing) = (width > 720 ? 3 : 2, OrbitMobileTokens.cardLandscapeAspect, 16)
            } else if traits.horizontalSizeClass == .regular {
                (columns, aspect, spacing) = (width >= 1000 ? 3 : 2, OrbitMobileTokens.cardWideAspect, 20)
            } else {
                (columns, aspect, spacing) = (width >= 540 ? 3 : 2, OrbitMobileTokens.cardUprightAspect, 16)
            }
        }
    }

    func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] index, environment in
            let width = environment.container.effectiveContentSize.width
            let traits = environment.traitCollection
            let cards = Cards(width: width, traits: traits)
            let section = self?.dataSource.sectionIdentifier(for: index)
            let layout: NSCollectionLayoutSection
            if section == .tabs {
                let count = CGFloat(cards.columns)
                let cardWidth = floor((width - cards.spacing * (count + 1)) / count)
                let height = NSCollectionLayoutDimension.absolute(
                    round(cardWidth / cards.aspect) + OrbitMobileOverviewCell.labelHeight(for: traits))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: height),
                    repeatingSubitem: NSCollectionLayoutItem(
                        layoutSize: .init(widthDimension: .absolute(cardWidth), heightDimension: height)),
                    count: cards.columns)
                group.interItemSpacing = .fixed(cards.spacing)
                layout = NSCollectionLayoutSection(group: group)
                layout.interGroupSpacing = cards.spacing + 4
            } else {
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(46))
                layout = NSCollectionLayoutSection(
                    group: .vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)]))
                if section != .favorites {
                    layout.boundarySupplementaryItems = [
                        NSCollectionLayoutBoundarySupplementaryItem(
                            layoutSize: size, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
                    ]
                }
            }
            layout.contentInsets = .init(top: 8, leading: cards.spacing, bottom: 16, trailing: cards.spacing)
            return layout
        }
    }
}
