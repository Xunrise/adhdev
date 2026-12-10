#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pseudo_json_reads_into_folds() {
        let folds = parse(include_str!("../test_data/pseudo/PaymentService.json"));

        assert_eq!(folds.len(), 22, "wishlang sent 22 folds for PaymentService.java");
        let class = &folds[1];
        assert_eq!(
            (class.start, class.end, class.zoom),
            (539, 3224, 0),
            "the class fold spans the whole class and shows at zoom 0"
        );
        assert_eq!(class.placeholder, "class PaymentService: …");
    }
}
